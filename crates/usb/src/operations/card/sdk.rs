//! Existing code only: borrow a stock call request, allocate data RAM, and
//! wait for the stock SDK's own callbacks. No executable bytes are uploaded.
use super::copy::{CopyProfile, CopyReceipt, Heap};
use super::*;
use crate::ff80::{SessionState, commands::diagnostic::DiagnosticTag};
use crate::operations::borrowed::BorrowedQueries;
use fujimod_catalog_card::StockSdk;

mod batch;

const SENTINEL: u32 = 0x713ef11e;
const REQUEST_BYTES: u32 = 36;
const DATA_OFFSET: u32 = 512;
const DATA_RESERVATION: u32 = DATA_OFFSET + 32;

/// The camera's card task writes the completion words while they are being read. A word
/// can then be part sentinel, part new (camera, 2026-12-22: status 0xf11e for 0).
fn half_written(word: u32) -> bool {
    let sentinel = SENTINEL.to_le_bytes();
    word != SENTINEL
        && word
            .to_le_bytes()
            .iter()
            .zip(sentinel)
            .any(|(a, b)| *a == b)
}

/// A number below `count` (a power of two): no repeat for `count` calls, neighbours in
/// time far apart, and a start that differs between runs.
fn request_number(count: u32) -> u32 {
    use std::sync::{
        OnceLock,
        atomic::{AtomicU32, Ordering},
    };
    static START: OnceLock<u32> = OnceLock::new();
    static NEXT: AtomicU32 = AtomicU32::new(0);
    let start = START.get_or_init(|| {
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
        now.map_or(0, |now| {
            (now.as_micros() as u32).wrapping_mul(0x9e37_79b9) >> 8
        })
    });
    let step = (count as u64 * 5 / 8) as u32 | 1;
    let calls = NEXT.fetch_add(1, Ordering::Relaxed);
    start.wrapping_add(calls.wrapping_mul(step)) % count
}

pub(super) struct Sdk<'a, 'p> {
    pub(super) host: Host<'a>,
    p: &'p StockSdk,
    slot: u32,
    table: u32,
    originals: Vec<(u32, Vec<u8>)>,
    base: Option<u32>,
    pool: u32,
    handle: Option<u32>,
    active: Option<(String, u32)>,
    position: Option<u32>,
    pending: bool,
    cursor: bool,
    /// Query output cell as first read; every later call's sequence guard re-verifies it.
    outputs: Option<Vec<u8>>,
    /// What the request area must hold when the next call opens: the original, or the
    /// consumed copy of the previous request (the dispatcher zeroed its first word).
    request_state: Vec<u8>,
    /// Set by cleanup: from then on every call puts the original request area back.
    settled: bool,
    /// File bytes per stock call: the profile's chunk, or the heap buffer of a copy.
    chunk: u32,
    copy: Option<&'p CopyProfile>,
    /// `base` came from the heap, so `free` gives it back.
    heap: bool,
    /// The query slot stays borrowed between the calls of a batch.
    held: bool,
    pub(super) receipt: CopyReceipt,
}
impl Sdk<'_, '_> {
    /// One stock call. `output` asks for the dispatcher's 8-byte result; a caller that
    /// ignores it saves two commands (no priming write, no capture read).
    async fn call(&mut self, target: u32, args: &[u32], output: bool) -> Result<Vec<u8>> {
        if self.held && !output {
            self.call_quiet(target, args).await?;
            return Ok(Vec::new());
        }
        require(
            args.len() <= 6 && !self.held,
            "Too many stock call arguments, or a batch is open",
        )?;
        let before = self.originals[0].1.clone();
        let state = self.request_state.clone();
        self.host.check(self.p.request, &state).await?;
        let mut w = vec![0; 9];
        w[0] = target;
        w[1..1 + args.len()].copy_from_slice(args);
        let request = words(&w);
        // The sequence below opens by comparing this cell with the value read
        // once per operation, so a change between calls still stops it before any write.
        let outputs = match &self.outputs {
            Some(outputs) => outputs.clone(),
            None => {
                let outputs = self.host.read(self.p.query_output, 8).await?;
                self.outputs = Some(outputs.clone());
                outputs
            }
        };
        let mut call = BorrowedQueries::new(
            Address(self.slot),
            Address(self.p.stock_callback),
            Address(self.p.query_output),
            outputs.clone(),
        )?;
        if output {
            call.call(
                Address(self.p.dispatcher),
                DiagnosticTag::Research(0),
                vec![(0, 0)],
                vec![0; 8],
            )?;
        } else {
            call.call_discarding_output(
                Address(self.p.dispatcher),
                DiagnosticTag::Research(0),
                vec![(0, 0)],
            )?;
        }
        self.host.write(self.p.request, &request).await?;
        let result = call.invoke(self.host.session, self.host.limits).await;
        if self.host.session.state() == SessionState::Ready {
            let current = self.host.read(self.p.request, REQUEST_BYTES).await?;
            let mut consumed = request.clone();
            consumed[..4].fill(0);
            require(
                current == request || current == consumed,
                "Stock request ownership changed; preserve RAM",
            )?;
            // The sequence has already restored and verified the callback slot and the
            // output cell. A consumed request area is left as it is while calls follow
            // (the next call's opening check expects exactly that); anything else, a
            // failed call, or the last call of the operation puts the original back, and
            // cleanup reads it once more.
            if current == consumed && result.is_ok() && !self.settled {
                self.request_state = consumed;
            } else {
                self.host.write(self.p.request, &before).await?;
                self.request_state = before;
            }
        }
        Ok(result?.remove(0).1)
    }
    fn base(&self) -> Result<u32> {
        self.base.ok_or_else(|| fail("No allocated card buffer"))
    }
    fn buffer(&self) -> Result<u32> {
        Ok((self.base()? + DATA_OFFSET + 31) & !31)
    }

    async fn read_buffer(&mut self, address: u32, size: u32) -> Result<Vec<u8>> {
        // Borrowing E1's publication pair costs eight control exchanges. A
        // small CPU read is cheaper and also avoids padding a tiny transfer.
        let cpu = self
            .host
            .limits
            .read
            .get()
            .min(self.host.session.info().advertised_packet_bytes.get());
        if size <= cpu.saturating_mul(8) {
            return self.host.read(address, size).await;
        }
        let Some(source) = self.p.bulk_source else {
            return self.host.read(address, size).await;
        };
        let padded = size.checked_add(31).ok_or(Error::AddressOverflow)? & !31;
        require(
            address.is_multiple_of(32) && padded <= self.chunk,
            "Invalid owned E1 range",
        )?;
        let original = self.host.read(source, 8).await?;
        let control = self.host.read(address, size.min(256)).await?;
        let selected = words(&[address, padded]);
        self.host.write(source, &selected).await?;
        self.host.check(source, &selected).await?;
        let result = self.read_pieces(padded).await;
        if self.host.session.state() == SessionState::Ready {
            self.host.check(source, &selected).await?;
            self.host.write(source, &original).await?;
            self.host.check(source, &original).await?;
        }
        let mut raw = result?;
        require(
            raw.starts_with(&control),
            "E1 file bytes differ from the CPU control read",
        )?;
        raw.truncate(size as usize);
        if self.copy.is_some() && size > 256 {
            // The head was compared above; the tail shows that the whole block had
            // left the CPU caches when E1 fetched it.
            let tail = self.host.read(address + size - 256, 256).await?;
            require(
                raw.ends_with(&tail),
                "E1 file bytes differ from the CPU control read",
            )?;
        }
        Ok(raw)
    }

    /// E1 from the published source: one transfer, or the copy profile's pieces.
    async fn read_pieces(&mut self, padded: u32) -> Result<Vec<u8>> {
        let piece = match self.copy {
            Some(copy) => copy
                .read_piece()
                .min(self.host.session.max_reply_bytes().get()),
            None => padded,
        };
        let began = Instant::now();
        let mut raw = Vec::with_capacity(padded as usize);
        while (raw.len() as u32) < padded {
            let offset = raw.len() as u32;
            let n = NonZeroU32::new(piece.min(padded - offset)).ok_or(Error::InvalidLength)?;
            raw.extend(self.host.session.read_data(offset, n).await?);
            self.receipt.e1_pieces += 1;
        }
        self.receipt.e1_us += began.elapsed().as_micros() as u64;
        Ok(raw)
    }

    /// Returns true when the caches are already synchronized for the device.
    async fn write_buffer(&mut self, address: u32, raw: &[u8]) -> Result<bool> {
        if let Some((copy, cells)) = self
            .copy
            .and_then(|copy| copy.upload.as_ref().map(|cells| (copy, cells)))
            // E0 costs about a dozen exchanges whatever the size.
            && raw.len() as u64 > 16 * u64::from(self.host.limits.write.get())
        {
            // Discard dirty cached aliases before DMA, as below.
            self.call(self.p.cache, &[], false).await?;
            let began = Instant::now();
            if self
                .host
                .upload_owned(cells, copy.piece_bytes, address, raw, self.chunk)
                .await?
            {
                self.receipt.e0_us += began.elapsed().as_micros() as u64;
                self.receipt.e0_pieces += (raw.len() as u32).div_ceil(copy.piece_bytes);
                // The buffer as the CPU sees it, after the caches were synchronized. The
                // stock driver copies the first and last packet of a piece with the CPU
                // and lets DMA place the rest, so the middle window lies inside a piece.
                self.call(self.p.cache, &[], false).await?;
                let last = raw.len() - 256;
                let piece = copy.piece_bytes as usize;
                let middle = (raw.len() / 2 / piece * piece + 2048).min(last);
                for at in [0, middle, last] {
                    require(
                        self.host.read(address + at as u32, 256).await? == raw[at..at + 256],
                        "E0 file bytes differ from the CPU control read",
                    )?;
                }
                return Ok(true);
            }
        }
        if self.copy.is_some() {
            self.receipt.cpu_written += raw.len() as u32;
        }
        if self
            .host
            .io
            .as_ref()
            .is_some_and(|io| io.admits_write(address, raw.len() as u32, self.chunk))
        {
            // Discard dirty cached aliases before DMA. Afterward no CPU access
            // touches the payload until the existing post-transfer sync.
            self.call(self.p.cache, &[], false).await?;
        }
        self.host.write_owned(address, raw, self.chunk).await?;
        Ok(false)
    }

    /// One block from the stock heap for a copy, or false when the heap cannot be
    /// shown to have room (the caller then uses the pool). The dispatcher drops
    /// return values, so the block is looked for in the heap, while other tasks go on
    /// allocating and freeing between any two exchanges. Size words of earlier blocks stay
    /// behind in free memory and look like live ones, so each request has its own size.
    async fn allocate_heap(&mut self, heap: &Heap) -> Result<bool> {
        let bytes = heap.buffer_bytes + DATA_RESERVATION + 8 * request_number(heap.sizes());
        let chunk = (bytes + 11) & !7;
        let mut tries = 0;
        loop {
            let top = self.host.word(heap.top_cell).await?;
            if top.is_multiple_of(8)
                && top >= heap.begin
                && top - heap.begin < chunk
                && u64::from(top) + u64::from(chunk) + u64::from(heap.reserve)
                    <= u64::from(heap.end)
            {
                break;
            }
            // Something of another task may sit above the block just freed: it goes soon.
            tries += 1;
            if tries == 3 {
                return Ok(false);
            }
            futures_timer::Delay::new(Duration::from_millis(20)).await;
        }
        self.call(heap.malloc, &[bytes], false).await?;
        let mut top = 0;
        for near in [true, true, true, true, false] {
            top = self.host.word(heap.top_cell).await?;
            // The block fits below the top from now on, or there is none.
            if top < heap.begin || top - heap.begin < chunk {
                return Ok(false);
            }
            if let Some(at) = self.find_heap_block(heap, chunk, top, near).await? {
                self.base = Some(at + 8);
                self.heap = true;
                self.chunk = heap.buffer_bytes;
                return Ok(true);
            }
        }
        Err(fail(format!(
            "The copy buffer was not found in the heap (top {top:#x}); it stays allocated until a restart"
        )))
    }

    /// The chunk with this request's size below the new top. The heap in use before was
    /// smaller than the request, so no free bin could hold it: it was cut at the top.
    /// Usually it ends right there; what other tasks allocated since then lies above it.
    async fn find_heap_block(
        &mut self,
        heap: &Heap,
        chunk: u32,
        top: u32,
        near: bool,
    ) -> Result<Option<u32>> {
        let last = top - chunk;
        let begin = (heap.begin + 7) & !7;
        let low = if near {
            last.saturating_sub(4096).max(begin)
        } else {
            begin
        };
        let mut high = last + 8;
        let mut found: Option<(u32, u32, u32)> = None;
        while high > found.map_or(low, |(at, ..)| at.saturating_sub(1024).max(begin)) {
            let from = high.saturating_sub(256).max(begin);
            let raw = self.host.read(from, high - from).await?;
            for offset in (0..high - from).step_by(8).rev() {
                let at = from + offset;
                let head = u32_at(&raw, offset as usize + 4);
                if head & !3 != chunk {
                    continue;
                }
                // A word left behind can lie above the block's own, inside the block, or
                // below it. Never guess between two: a lost block costs speed, a wrong
                // one the heap.
                if found.is_some() {
                    return Ok(None);
                }
                found = Some((at, head, u32_at(&raw, offset as usize)));
            }
            high = from;
        }
        Ok(match found {
            Some((at, head, before)) if self.is_live_chunk(heap, at, head, before).await? => {
                Some(at)
            }
            _ => None,
        })
    }

    /// The bookkeeping around a block in use: the size word behind it says so, and its
    /// own says whether the chunk before it is in use, or free with the size noted here.
    async fn is_live_chunk(
        &mut self,
        heap: &Heap,
        at: u32,
        head: u32,
        before: u32,
    ) -> Result<bool> {
        let behind = at + (head & !3);
        let next = self.host.word(behind + 4).await?;
        let size = next & !3;
        if next & 1 == 0 || size < 16 || size > heap.end.saturating_sub(behind) {
            return Ok(false);
        }
        match head & 3 {
            1 => Ok(true),
            0 if before >= 16 && before.is_multiple_of(8) && before <= at - heap.begin => {
                Ok(self.host.word(at - before + 4).await? == before | 1)
            }
            _ => Ok(false),
        }
    }

    async fn allocate(&mut self, bulk: bool) -> Result<()> {
        if bulk
            && let Some(heap) = self.copy.and_then(|copy| copy.heap.as_ref())
            && self.allocate_heap(heap).await?
        {
            return Ok(());
        }
        self.host.put(self.p.error, SENTINEL).await?;
        let result = self
            .call(
                self.p.allocate,
                &[
                    self.pool,
                    self.p.chunk_bytes + DATA_RESERVATION,
                    self.p.query_output,
                    0,
                ],
                true,
            )
            .await?;
        let base = u32_at(&result, 0);
        require(
            self.host.word(self.p.error).await? == SENTINEL,
            "RAM allocation failed",
        )?;
        // The stock allocator handed this block out, so cleanup gives it back even when it lies outside the located
        // pool and is never used: otherwise every refused attempt holds one more block until the camera restarts.
        if base != 0 {
            self.base = Some(base);
        }
        require(
            base >= self.p.pool_begin + 4
                && u64::from(base) + u64::from(self.p.chunk_bytes) + u64::from(DATA_RESERVATION)
                    <= u64::from(self.p.pool_begin) + u64::from(self.p.pool_bytes)
                && base.is_multiple_of(4),
            "Allocation outside the located RAM pool",
        )?;
        Ok(())
    }
    /// The value sentinel is only needed by a caller that reads the value back.
    async fn start(&mut self, target: u32, args: &[u32], value_required: bool) -> Result<()> {
        require(!self.pending, "A card callback is outstanding")?;
        self.host.put(self.p.status, SENTINEL).await?;
        if value_required {
            self.host.put(self.p.value, SENTINEL).await?;
        }
        self.pending = true;
        self.receipt.file_calls += 1;
        self.call(target, args, false).await?;
        Ok(())
    }
    /// Both completion words in one read when they are near each other.
    async fn status_and_value(&mut self) -> Result<(u32, u32)> {
        let (status, value) = (self.p.status, self.p.value);
        let low = status.min(value);
        let span = status.max(value) - low + 4;
        if span <= 256 {
            let raw = self.host.read(low, span).await?;
            return Ok((
                u32_at(&raw, (status - low) as usize),
                u32_at(&raw, (value - low) as usize),
            ));
        }
        Ok((self.host.word(status).await?, self.host.word(value).await?))
    }
    async fn completion(&mut self, value_required: bool) -> Result<(u32, u32)> {
        let deadline = Instant::now() + Duration::from_secs(30);
        let mut polls = 0;
        let mut before = None;
        loop {
            let (status, value) = self.status_and_value().await?;
            if (half_written(status) || value_required && half_written(value))
                && before != Some((status, value))
            {
                // Read again at once; the same words twice are what the camera means.
                before = Some((status, value));
                continue;
            }
            if status != SENTINEL && (!value_required || status != 0 || value != SENTINEL) {
                self.pending = false;
                return Ok((status, value));
            }
            if Instant::now() >= deadline {
                self.host.session.invalidate_completion();
                return Err(fail("SDK callback completion unknown; retain RAM"));
            }
            let delay = match self.copy {
                Some(_) => copy::poll_delay(polls),
                None => Duration::from_millis(10),
            };
            polls += 1;
            self.receipt.polls += 1;
            if !delay.is_zero() {
                futures_timer::Delay::new(delay).await;
            }
        }
    }
    async fn io(&mut self, target: u32, args: &[u32], value_required: bool) -> Result<(u32, u32)> {
        let mut arguments = vec![self.p.completion];
        arguments.extend(args);
        let began = Instant::now();
        let result = if self.held {
            self.run_held(Vec::new(), target, &arguments, value_required)
                .await
        } else {
            self.start(target, &arguments, value_required).await?;
            self.completion(value_required).await
        };
        self.receipt.file_us += began.elapsed().as_micros() as u64;
        result
    }
    async fn path(&mut self, path: &str) -> Result<()> {
        self.host
            .write(self.base()?, &[path.as_bytes(), b"\0"].concat())
            .await
    }
    async fn open(&mut self, path: &str, mode: u32) -> Result<()> {
        if self
            .active
            .as_ref()
            .is_some_and(|(p, m)| p == path && *m == mode)
            && self.handle.is_some()
        {
            return Ok(());
        }
        self.close().await?;
        self.path(path).await?;
        let (status, handle) = self.io(self.p.open, &[self.base()?, mode], true).await?;
        require(status == 0, &format!("Card open failed: {status:#x}"))?;
        require(
            handle > 0 && handle <= 0x0fffffff,
            "Invalid SD0 file handle",
        )?;
        self.handle = Some(handle);
        self.active = Some((path.to_owned(), mode));
        self.position = if mode == 2 { None } else { Some(0) };
        Ok(())
    }
    async fn seek(&mut self, offset: u32) -> Result<()> {
        if self.position == Some(offset) {
            return Ok(());
        }
        let (status, _) = self
            .io(
                self.p.seek,
                &[self.handle.expect("opened"), offset, 0, 0],
                false,
            )
            .await?;
        require(status == 0, "SDK seek failed")?;
        self.position = Some(offset);
        Ok(())
    }
    pub(super) fn idle(&self) -> bool {
        !self.pending && !self.cursor
    }

    pub(super) async fn close(&mut self) -> Result<()> {
        if let Some(handle) = self.handle {
            let (status, _) = self.io(self.p.close, &[handle, 0], false).await?;
            require(status == 0, &format!("Card close failed: {status:#x}"))?;
            self.handle = None;
            self.active = None;
            self.position = None;
        }
        Ok(())
    }
    async fn scan(&mut self, pattern: &str, directories: bool) -> Result<Vec<DirectoryEntry>> {
        let began = Instant::now();
        let entries = self.scan_all(pattern, directories).await;
        self.receipt.scan_us += began.elapsed().as_micros() as u64;
        entries
    }
    async fn scan_all(&mut self, pattern: &str, directories: bool) -> Result<Vec<DirectoryEntry>> {
        self.close().await?;
        require(
            !self.cursor && self.handle.is_none(),
            "SDK directory cursor already held",
        )?;
        let (folder, pattern) = pattern.rsplit_once('\\').ok_or(Error::InvalidToken)?;
        require(
            folder.len() < 32 && pattern.len() <= 12,
            "SDK directory pattern too long",
        )?;
        let base = self.base()?;
        let mut payload = vec![0; 60];
        payload[..8].copy_from_slice(&words(&[self.p.completion, base + 256]));
        payload[8..8 + folder.len()].copy_from_slice(folder.as_bytes());
        payload[40..40 + pattern.len()].copy_from_slice(pattern.as_bytes());
        payload[56..60].copy_from_slice(&0u32.to_le_bytes());
        let mut entries = Vec::new();
        let mut code = if directories {
            self.p.directory_first_code
        } else {
            self.p.list_first_code
        };
        let mut size = 60;
        self.cursor = true;
        // The receiver task id is fixed while the card SDK runs, so read it once per scan.
        let receiver = self.host.read(self.p.receiver_cell, 1).await?[0];
        require(receiver != 0, "SDK task is unavailable")?;
        loop {
            // Persistent command and payload survive the asynchronous workers. One
            // write refreshes the payload at +64 and the command at +128 (the four
            // bytes between are zero); the first command reads 60 payload bytes and
            // later ones only the first 8.
            let command = words(&[u32::from(code) | u32::from(receiver) << 24, size, base + 64]);
            let mut block = payload.clone();
            block.extend_from_slice(&[0; 4]);
            block.extend_from_slice(&command);
            let status = if self.held {
                self.scan_held(base + 64, block, base + 128).await?
            } else {
                self.host.write(base + 64, &block).await?;
                self.start(self.p.send, &[base + 128], false).await?;
                self.completion(false).await?.0
            };
            if status != 0 {
                require(
                    status == self.p.end_of_directory_status,
                    &format!("Directory scan failed: {status:#x}"),
                )?;
                self.cursor = false;
                return Ok(entries);
            }
            let raw = self
                .host
                .read(base + 256, self.p.directory_context_bytes)
                .await?;
            let attributes = raw[self.p.directory_attribute_offset as usize];
            if attributes & 8 == 0 && (directories || attributes & 0x10 == 0) {
                let mut end = raw[..48].iter().position(|&v| v == 0).unwrap_or(48);
                // The folder scan reports a subfolder as its full path with a trailing backslash ("A:\\FFDB\\")
                // and attribute byte 0 (emulator, X-T4 2.12, 2026-12-03).
                let slash_dir = directories && end > 0 && raw[end - 1] == b'\\';
                if slash_dir {
                    end -= 1;
                }
                let tail = raw[..end]
                    .rsplit(|&v| v == b'\\' || v == b':')
                    .next()
                    .unwrap_or(&[]);
                let mut name = Vec::new();
                let dotted = tail.contains(&b'.');
                for (i, &byte) in tail.iter().enumerate() {
                    if !dotted && i == 8 {
                        name.push(b'.')
                    }
                    if byte != b' ' {
                        name.push(byte)
                    }
                }
                if name.last() == Some(&b'.') {
                    name.pop();
                }
                require(
                    !name.is_empty()
                        && name.len() <= 12
                        && name
                            .iter()
                            .all(|b| b.is_ascii_graphic() && !b"\\/:".contains(b)),
                    "Invalid SDK directory name",
                )?;
                let bytes = directory_size(
                    &raw,
                    self.p.directory_size_offset as usize,
                    self.p.directory_size_bytes,
                )?;
                entries.push(DirectoryEntry {
                    directory: slash_dir || attributes & 0x10 != 0,
                    read_only: attributes & 1 != 0,
                    name: String::from_utf8(name).map_err(|_| Error::InvalidToken)?,
                    bytes,
                });
            }
            code = if directories {
                self.p.directory_next_code
            } else {
                self.p.list_next_code
            };
            size = 8;
            require(entries.len() < 1_000_000, "Directory scan limit exceeded")?;
        }
    }
    pub(super) async fn transfer(&mut self, request: Request) -> Result<Response> {
        match request {
            Request::List { pattern } => Ok(Response::Entries(
                self.scan(&pattern, false)
                    .await?
                    .into_iter()
                    .map(|e| Entry {
                        name: e.name,
                        bytes: e.bytes,
                    })
                    .collect(),
            )),
            Request::ReadDirectory { path } => {
                let pattern = format!("{}\\*.*", path.trim_end_matches('\\'));
                let mut entries = self.scan(&pattern, false).await?;
                entries.extend(self.scan(&pattern, true).await?);
                Ok(Response::Directory(entries))
            }
            Request::Shrink { path, size } => {
                self.open(&path, 2).await?;
                let (status, _) = self
                    .io(
                        self.p.close,
                        &[self.handle.expect("opened"), size, 0],
                        false,
                    )
                    .await?;
                require(status == 0, "SDK truncate failed")?;
                self.handle = None;
                self.active = None;
                self.position = None;
                Ok(Response::Done)
            }
            Request::Create { path } => {
                self.close().await?;
                self.open(&path, 1).await?;
                self.close().await?;
                Ok(Response::Done)
            }
            Request::ReadAt { path, offset, size } => {
                if size == 0 {
                    return Ok(Response::Bytes(Vec::new()));
                }
                self.open(&path, 0).await?;
                self.seek(offset).await?;
                let mut data = Vec::with_capacity(size as usize);
                while data.len() < size as usize {
                    let count = self.chunk.min(size - data.len() as u32);
                    let buffer = self.buffer()?;
                    let (status, n) = self
                        .io(
                            self.p.read,
                            &[self.handle.expect("opened"), count, buffer],
                            true,
                        )
                        .await?;
                    require(status == 0 && n <= count, "SDK ranged read failed")?;
                    if n > 0 {
                        self.call(self.p.cache, &[], false).await?;
                        data.extend(self.read_buffer(buffer, n).await?);
                    }
                    self.position = self.position.and_then(|p| p.checked_add(n));
                    if n < count {
                        break;
                    }
                }
                Ok(Response::Bytes(data))
            }
            Request::WriteAt { path, offset, data } => {
                self.open(&path, 2).await?;
                self.seek(offset).await?;
                for raw in data.chunks(self.chunk as usize) {
                    let buffer = self.buffer()?;
                    if !self.write_buffer(buffer, raw).await? {
                        self.call(self.p.cache, &[], false).await?;
                    }
                    let (status, n) = self
                        .io(
                            self.p.write,
                            &[self.handle.expect("opened"), raw.len() as u32, buffer],
                            true,
                        )
                        .await?;
                    require(
                        status == 0 && n as usize == raw.len(),
                        "SDK ranged write failed",
                    )?;
                    self.position = self.position.and_then(|p| p.checked_add(n));
                }
                Ok(Response::Done)
            }
            Request::Delete { path } => {
                if !self.scan(&path, false).await?.is_empty() {
                    self.path(&path).await?;
                    let (status, _) = self.io(self.p.unlink, &[self.base()?], false).await?;
                    require(status == 0, &format!("Card unlink failed: {status:#x}"))?;
                }
                require(
                    self.scan(&path, false).await?.is_empty(),
                    "Deleted card file remains visible",
                )?;
                Ok(Response::Done)
            }
            Request::Read {
                path,
                max_bytes,
                expected_bytes,
            } => {
                self.close().await?;
                self.open(&path, 0).await?;
                let mut data = Vec::new();
                // The X-T4 2.12 stock read returns a nonzero status, not a zero count, when it is called at the end
                // of a file whose size is an exact multiple of the chunk (emulator, 2026-12-02). An error at a chunk
                // boundary is therefore accepted as the end only if the directory entry confirms the size read.
                let mut boundary_error = None;
                loop {
                    let size = match expected_bytes {
                        // Known size: ask for exactly what is missing; no probe past the end.
                        Some(expected) => self.chunk.min(expected - data.len() as u32),
                        None => self.chunk.min(
                            max_bytes
                                .saturating_sub(data.len() as u32)
                                .saturating_add(1),
                        ),
                    };
                    let buffer = self.buffer()?;
                    let (status, n) = self
                        .io(
                            self.p.read,
                            &[self.handle.expect("opened"), size, buffer],
                            true,
                        )
                        .await?;
                    // The same goes for the very first read of an empty file; the copy path accepts that too.
                    if expected_bytes.is_none()
                        && status != 0
                        && (!data.is_empty() || self.copy.is_some())
                        && data.len() % self.chunk as usize == 0
                    {
                        boundary_error = Some(status);
                        break;
                    }
                    require(
                        status == 0 && n <= size,
                        &format!(
                            "SDK read failed or returned an invalid count (status {status:#x}, \
                             {n} of {size} bytes at {})",
                            data.len()
                        ),
                    )?;
                    require(
                        data.len() as u64 + u64::from(n) <= u64::from(max_bytes),
                        "File exceeds requested limit",
                    )?;
                    if n > 0 {
                        self.call(self.p.cache, &[], false).await?;
                        data.extend(self.read_buffer(buffer, n).await?);
                    }
                    if let Some(expected) = expected_bytes {
                        require(
                            n == size,
                            &format!(
                                "File is shorter than the expected {expected} bytes ({} read)",
                                data.len()
                            ),
                        )?;
                        if data.len() as u32 == expected {
                            break;
                        }
                    } else if n < size {
                        break;
                    }
                }
                self.close().await?;
                if let Some(status) = boundary_error {
                    let entries = self.scan(&path, false).await?;
                    require(
                        entries.len() == 1 && entries[0].bytes as usize == data.len(),
                        &format!(
                            "SDK read failed or returned an invalid count (status {status:#x} at {})",
                            data.len()
                        ),
                    )?;
                }
                Ok(Response::Bytes(data))
            }
            Request::Write { path, data } => {
                self.open(&path, 1).await?;
                for raw in data.chunks(self.chunk as usize) {
                    let buffer = self.buffer()?;
                    if !self.write_buffer(buffer, raw).await? {
                        self.call(self.p.cache, &[], false).await?;
                    }
                    let (status, n) = self
                        .io(
                            self.p.write,
                            &[self.handle.expect("opened"), raw.len() as u32, buffer],
                            true,
                        )
                        .await?;
                    require(
                        status == 0 && n as usize == raw.len(),
                        "SDK short/error write",
                    )?;
                }
                self.close().await?;
                Ok(Response::Done)
            }
            Request::ReadMany { files } => Ok(Response::Files(self.read_many(&files).await?)),
            Request::WriteMany { files } => {
                self.write_many(&files).await?;
                Ok(Response::Done)
            }
            Request::DeleteMany { paths } => self.delete_many(&paths).await,
        }
    }
    pub(super) async fn cleanup(&mut self) -> Result<()> {
        let result = self.give_back().await;
        if result.is_err() && self.held && self.host.session.state() == SessionState::Ready {
            // Whatever went wrong, the firmware gets its query slot back.
            self.release().await?;
        }
        result
    }
    async fn give_back(&mut self) -> Result<()> {
        if self.host.session.state() == SessionState::Ready && !self.idle() {
            // The buffer stays with an uncertain call; the query slot need not.
            self.release().await?;
        }
        require(
            self.host.session.state() == SessionState::Ready && !self.pending && !self.cursor,
            "Uncertain card operation; retain RAM",
        )?;
        self.settled = true;
        let closed = self.close().await;
        if closed.is_err() {
            if self.host.session.state() != SessionState::Ready || self.pending {
                return closed;
            }
            // The close came back and was refused, so no transfer is under way: report
            // it, but give everything else back first.
            self.handle = None;
            self.active = None;
            self.position = None;
        }
        if let Some(base) = self.base
            && self.heap
        {
            let heap = self
                .copy
                .and_then(|copy| copy.heap.as_ref())
                .expect("heap block");
            self.call(heap.free, &[base], false).await?;
            self.base = None;
            self.heap = false;
        }
        if let Some(base) = self.base {
            self.host.put(self.p.error, SENTINEL).await?;
            self.call(self.p.release, &[self.pool, base], false).await?;
            require(
                self.host.word(self.p.error).await? == SENTINEL,
                "RAM pool release failed",
            )?;
            self.base = None;
        }
        self.release().await?;
        let mut written = Vec::new();
        for (index, (address, raw)) in self.originals.clone().into_iter().enumerate() {
            // The request area is normally already original; reading it first
            // saves the write when so, and a difference is still rewritten and verified.
            if index == 0 {
                if self.host.read(address, raw.len() as u32).await? == raw {
                    continue;
                }
                self.host.write(address, &raw).await?;
                self.host.check(address, &raw).await?;
                continue;
            }
            self.host.write(address, &raw).await?;
            written.push((address, raw));
        }
        // Verify after all writes; cells close together are read back together.
        let cells: Vec<(u32, &[u8])> = written.iter().map(|(a, r)| (*a, &r[..])).collect();
        self.host.check_cells(&cells).await?;
        require(
            self.host.word(self.p.callback_table_pointer).await? == self.table,
            "Service table pointer changed",
        )?;
        require(
            format!(
                "{:x}",
                Sha256::digest(self.host.read(self.table, self.p.table_bytes).await?)
            ) == self.p.table_sha256,
            "Service callbacks were not restored",
        )?;
        closed
    }
}

pub(super) async fn prepare<'a, 'p>(
    mut host: Host<'a>,
    p: &'p StockSdk,
    copy: Option<&'p CopyProfile>,
    bulk: bool,
) -> Result<Sdk<'a, 'p>> {
    require(
        p.chunk_bytes > 0
            && p.chunk_bytes <= 1024 * 1024
            && p.pool_bytes >= p.chunk_bytes + DATA_RESERVATION
            && p.table_bytes >= p.callback_offset + 4,
        "Invalid stock SDK geometry",
    )?;
    require(
        p.directory_context_bytes >= 48
            && p.directory_context_bytes <= 256
            && p.directory_attribute_offset < p.directory_context_bytes
            && matches!(p.directory_size_bytes, 4 | 8)
            && u64::from(p.directory_size_offset) + u64::from(p.directory_size_bytes)
                <= u64::from(p.directory_context_bytes),
        "Invalid directory layout",
    )?;
    // Reads only: one pass over every small cell, sharing a read where cells are close.
    let mut cells = host
        .read_cells(&[
            (p.ui_address, 4),
            (p.sdk_table_cell, 4),
            (p.drive_map, 4),
            (p.callback_table_pointer, 4),
            (p.request, REQUEST_BYTES),
            (p.status, 4),
            (p.value, 4),
            (p.error, 4),
            (p.pool_id, 4),
        ])
        .await?
        .into_iter();
    let mut next = || cells.next().expect("one result per cell");
    let ui = u32_at(&next(), 0);
    let sdk_table_cell = u32_at(&next(), 0);
    let drive_map = u32_at(&next(), 0);
    let table = u32_at(&next(), 0);
    let originals: Vec<(u32, Vec<u8>)> = [p.request, p.status, p.value, p.error]
        .into_iter()
        .map(|address| (address, next()))
        .collect();
    let pool = u32_at(&next(), 0);
    require(
        matches!(p.ui_mode_bytes, 1 | 2 | 4) && ui & p.ui_mode_mask() == p.normal_ui,
        "Card access requires normal REC",
    )?;
    require(
        sdk_table_cell == p.sdk_table && drive_map == 0,
        "SD0 SDK unavailable",
    )?;
    require(table.is_multiple_of(4), "Service callback table differs")?;
    let table_raw = host.read(table, p.table_bytes).await?;
    require(
        format!("{:x}", Sha256::digest(&table_raw)) == p.table_sha256,
        "Service callback table differs",
    )?;
    let slot = table
        .checked_add(p.callback_offset)
        .ok_or(Error::AddressOverflow)?;
    require(
        table_bytes_word(&table_raw, p.callback_offset)? == p.stock_callback,
        "Query callback differs",
    )?;
    require(
        u32_at(&originals[0].1, 0) == 0 && u32_at(&originals[0].1, 32) == 0,
        "Stock dispatcher has outstanding callbacks",
    )?;
    let originals_request = originals[0].1.clone();
    require(pool > 0 && pool < 0x8000, "Stock pool unavailable")?;
    let mut sdk = Sdk {
        host,
        p,
        slot,
        table,
        originals,
        base: None,
        pool,
        handle: None,
        active: None,
        position: None,
        pending: false,
        cursor: false,
        outputs: None,
        request_state: originals_request,
        settled: false,
        chunk: p.chunk_bytes,
        copy,
        heap: false,
        held: false,
        receipt: CopyReceipt::default(),
    };
    let ready = match sdk.allocate(bulk).await {
        Ok(()) if copy.is_some() => sdk.hold().await,
        allocated => allocated,
    };
    if let Err(error) = ready {
        return match sdk.cleanup().await {
            Ok(()) => Err(error),
            Err(cleanup) => {
                sdk.host.session.invalidate_completion();
                Err(fail(format!("{error}; cleanup: {cleanup}")))
            }
        };
    }
    Ok(sdk)
}

pub(super) async fn execute(
    host: Host<'_>,
    p: &StockSdk,
    copy: Option<&CopyProfile>,
    request: Request,
    receipt: &mut CopyReceipt,
) -> Result<Response> {
    // Listing and deleting move no file bytes: the plain pool block serves them.
    let bulk = !matches!(
        request,
        Request::List { .. }
            | Request::ReadDirectory { .. }
            | Request::Delete { .. }
            | Request::DeleteMany { .. }
    );
    let mut sdk = prepare(host, p, copy, bulk).await?;
    sdk.receipt.heap = sdk.heap;
    sdk.receipt.buffer_bytes = sdk.chunk;
    let result = sdk.transfer(request).await;
    let cleanup = sdk.cleanup().await;
    *receipt = sdk.receipt.clone();
    match (result, cleanup) {
        (Ok(value), Ok(())) => Ok(value),
        (Err(error), Ok(())) => Err(error),
        (result, Err(cleanup)) => Err(fail(format!(
            "{}; cleanup: {cleanup}",
            result
                .err()
                .map(|e| e.to_string())
                .unwrap_or_else(|| "Card transfer completed".into())
        ))),
    }
}

fn table_bytes_word(raw: &[u8], offset: u32) -> Result<u32> {
    // the slot must lie inside the hashed table bytes (a profile with it outside would otherwise panic here)
    require(
        (offset as usize)
            .checked_add(4)
            .is_some_and(|end| end <= raw.len()),
        "Query callback outside the hashed table",
    )?;
    Ok(u32_at(raw, offset as usize))
}

fn directory_size(raw: &[u8], offset: usize, width: u32) -> Result<u32> {
    require(matches!(width, 4 | 8), "Invalid directory size width")?;
    require(
        offset
            .checked_add(width as usize)
            .is_some_and(|end| end <= raw.len()),
        "Truncated directory size field",
    )?;
    if width == 8 {
        require(
            u32_at(raw, offset + 4) == 0,
            "Directory file size exceeds 32 bits",
        )?;
    }
    Ok(u32_at(raw, offset))
}

#[cfg(test)]
mod directory_size_tests {
    use super::directory_size;

    #[test]
    fn allocation_word_is_not_part_of_a_four_byte_size() {
        let raw = [42, 0, 0, 0, 0, 16, 0, 0];
        assert_eq!(directory_size(&raw, 0, 4).unwrap(), 42);
        assert!(directory_size(&raw, 0, 8).is_err());
        assert_eq!(directory_size(&raw[..4], 0, 4).unwrap(), 42);
    }

    #[test]
    fn eight_byte_sizes_and_bounds_remain_checked() {
        assert_eq!(
            directory_size(&[42, 0, 0, 0, 0, 0, 0, 0], 0, 8).unwrap(),
            42
        );
        assert!(directory_size(&[0; 4], 0, 8).is_err());
        assert!(directory_size(&[0; 8], 0, 3).is_err());
        assert!(directory_size(&[0; 8], usize::MAX, 4).is_err());
    }
}
