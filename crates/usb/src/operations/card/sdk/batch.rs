//! Calls through a query slot that stays borrowed for a whole operation, and many
//! small files in one operation: one borrow, one buffer, one bulk transfer per buffer
//! load. The stock calls stay the same; what is saved is the bookkeeping around them.
use super::*;
use crate::{
    error::ProtocolError,
    ff80::{
        commands::diagnostic::{CommandStatus, DiagnosticReply},
        sequence::SequenceCommand,
    },
};
use std::collections::{BTreeMap, BTreeSet};

/// Files in the buffer start on their own cache line.
const ALIGN: u32 = 64;
/// Do not start another read with less room than this left in the buffer.
const MIN_ROOM: u32 = 4096;

fn align(n: u32) -> u32 {
    (n + ALIGN - 1) & !(ALIGN - 1)
}
fn write(address: u32, bytes: Vec<u8>) -> SequenceCommand {
    SequenceCommand::Write {
        address: Address(address),
        bytes,
    }
}
fn read(address: u32, size: u32, expected: Option<Vec<u8>>) -> Result<SequenceCommand> {
    Ok(SequenceCommand::Read {
        range: range(address, size)?,
        expected,
    })
}

impl Sdk<'_, '_> {
    /// Borrow the query slot for all calls until `release`. The session belongs to
    /// this operation, so nobody else can send a query meanwhile.
    pub(super) async fn hold(&mut self) -> Result<()> {
        let stock = words(&[self.p.stock_callback]);
        let borrowed = words(&[self.p.dispatcher]);
        let replies = self
            .host
            .session
            .sequence(
                vec![
                    read(self.slot, 4, Some(stock))?,
                    read(self.p.query_output, 8, self.outputs.clone())?,
                    read(
                        self.p.request,
                        REQUEST_BYTES,
                        Some(self.request_state.clone()),
                    )?,
                    write(self.slot, borrowed.clone()),
                    read(self.slot, 4, Some(borrowed))?,
                ],
                self.host.limits,
            )
            .await?;
        self.outputs = Some(replies[1].clone());
        self.held = true;
        Ok(())
    }

    /// Give the query slot and its output cell back and prove it.
    pub(super) async fn release(&mut self) -> Result<()> {
        if !self.held {
            return Ok(());
        }
        let stock = words(&[self.p.stock_callback]);
        let borrowed = words(&[self.p.dispatcher]);
        let outputs = self.outputs.clone().expect("read by hold");
        self.host
            .session
            .sequence(
                vec![
                    read(self.slot, 4, Some(borrowed))?,
                    write(self.slot, stock.clone()),
                    write(self.p.query_output, outputs.clone()),
                    read(self.slot, 4, Some(stock))?,
                    read(self.p.query_output, 8, Some(outputs))?,
                ],
                self.host.limits,
            )
            .await?;
        self.held = false;
        Ok(())
    }

    /// One stock call through the held slot; `before` runs ahead of it and `after` is
    /// read behind it, all in one sequence. The dispatcher clears the request's first
    /// word when it has taken the call.
    async fn call_held(
        &mut self,
        target: u32,
        args: &[u32],
        before: Vec<SequenceCommand>,
        after: Option<(u32, u32)>,
    ) -> Result<Vec<u8>> {
        require(args.len() <= 6, "Too many stock call arguments")?;
        let mut w = vec![0; 9];
        w[0] = target;
        w[1..1 + args.len()].copy_from_slice(args);
        let request = words(&w);
        let mut consumed = request.clone();
        consumed[..4].fill(0);
        let query = before.len() + 1;
        let mut commands = before;
        commands.push(write(self.p.request, request));
        commands.push(SequenceCommand::Query {
            tag: DiagnosticTag::Research(0),
            statuses: None,
        });
        // A file call shows by its completion words that it was taken; any other call
        // shows it by the request area.
        commands.push(match after {
            Some((address, size)) => read(address, size, None)?,
            None => read(self.p.request, REQUEST_BYTES, Some(consumed.clone()))?,
        });
        let mut replies = self
            .host
            .session
            .sequence(commands, self.host.limits)
            .await?;
        self.request_state = consumed;
        let result = replies.pop().expect("one reply per command");
        match DiagnosticReply::decode(replies[query].clone(), 0x450006)?.status {
            CommandStatus::Success => Ok(result),
            CommandStatus::DeviceError { .. } => Err(ProtocolError::ExpectationMismatch.into()),
        }
    }

    pub(super) async fn call_quiet(&mut self, target: u32, args: &[u32]) -> Result<()> {
        self.call_held(target, args, Vec::new(), None).await?;
        Ok(())
    }

    /// One asynchronous stock call through the held slot, up to its completion words.
    pub(super) async fn run_held(
        &mut self,
        mut before: Vec<SequenceCommand>,
        target: u32,
        arguments: &[u32],
        value_required: bool,
    ) -> Result<(u32, u32)> {
        require(!self.pending, "A card callback is outstanding")?;
        before.push(write(self.p.status, words(&[SENTINEL])));
        if value_required {
            before.push(write(self.p.value, words(&[SENTINEL])));
        }
        let (status_at, value_at) = (self.p.status, self.p.value);
        let low = status_at.min(value_at);
        let span = status_at.max(value_at) - low + 4;
        let near = span <= 256;
        let after = if near { (low, span) } else { (status_at, 4) };
        self.pending = true;
        self.receipt.file_calls += 1;
        let raw = self
            .call_held(target, arguments, before, Some(after))
            .await?;
        let status = u32_at(&raw, (status_at - after.0) as usize);
        let value = if near {
            u32_at(&raw, (value_at - low) as usize)
        } else {
            SENTINEL
        };
        let done = status != SENTINEL
            && !half_written(status)
            && (!value_required || status != 0 || value != SENTINEL)
            && (!value_required || !half_written(value));
        if done {
            self.pending = false;
            return Ok((status, value));
        }
        self.completion(value_required).await
    }

    /// One step of a directory scan: the message block, then the stock send.
    pub(super) async fn scan_held(&mut self, at: u32, block: Vec<u8>, message: u32) -> Result<u32> {
        let before = vec![write(at, block)];
        let (status, _) = self
            .run_held(before, self.p.send, &[message], false)
            .await?;
        Ok(status)
    }

    /// Open for reading (0) or as a new file (1); the stock status when refused.
    async fn open_held(&mut self, path: &str, mode: u32) -> Result<Option<u32>> {
        let base = self.base()?;
        let name = write(base, [path.as_bytes(), b"\0"].concat());
        let arguments = [self.p.completion, base, mode];
        let began = Instant::now();
        let (status, handle) = self
            .run_held(vec![name], self.p.open, &arguments, true)
            .await?;
        self.receipt.file_us += began.elapsed().as_micros() as u64;
        if status != 0 {
            return Ok(Some(status));
        }
        require(
            handle > 0 && handle <= 0x0fffffff,
            "Invalid SD0 file handle",
        )?;
        self.handle = Some(handle);
        Ok(None)
    }

    /// The files read into the buffer so far, over E1 in one go.
    async fn collect(
        &mut self,
        loaded: &mut Vec<(usize, u32, u32)>,
        files: &mut [BatchFile],
    ) -> Result<()> {
        let used = loaded.iter().map(|(_, at, n)| at + n).max().unwrap_or(0);
        if used > 0 {
            self.call_quiet(self.p.cache, &[]).await?;
            let buffer = self.buffer()?;
            let raw = self.read_buffer(buffer, used).await?;
            for &(index, at, n) in loaded.iter() {
                files[index] = BatchFile::Bytes(raw[at as usize..(at + n) as usize].to_vec());
            }
        }
        loaded.clear();
        Ok(())
    }

    /// Read whole files. A file that cannot be opened or read, or that is larger than
    /// its limit or the buffer, is reported and does not stop the others.
    pub(super) async fn read_many(&mut self, wanted: &[(String, u32)]) -> Result<Vec<BatchFile>> {
        require(self.held, "Many files need a copy profile")?;
        let buffer = self.buffer()?;
        let mut files = vec![BatchFile::TooLarge; wanted.len()];
        let mut loaded = Vec::new();
        let (mut index, mut used) = (0, 0);
        while let Some((path, max_bytes)) = wanted.get(index) {
            let room = self.chunk - used;
            if used > 0 && room < MIN_ROOM {
                self.collect(&mut loaded, &mut files).await?;
                used = 0;
                continue;
            }
            if let Some(status) = self.open_held(path, 0).await? {
                files[index] = BatchFile::NotOpened(status);
                index += 1;
                continue;
            }
            // One byte more than allowed, so a longer file shows itself.
            let size = room.min(max_bytes.saturating_add(1));
            let handle = self.handle.expect("opened");
            let (status, n) = self
                .io(self.p.read, &[handle, size, buffer + used], true)
                .await?;
            require(
                status != 0 || n <= size,
                "SDK read returned an invalid count",
            )?;
            self.close().await?;
            if status != 0 {
                files[index] = BatchFile::NotRead(status);
            } else if n > *max_bytes {
                files[index] = BatchFile::TooLarge;
            } else if n == size {
                // The buffer ended before the file did: again with an empty buffer.
                if used > 0 {
                    self.collect(&mut loaded, &mut files).await?;
                    used = 0;
                    continue;
                }
                files[index] = BatchFile::TooLarge;
            } else {
                loaded.push((index, used, n));
                if n == 0 {
                    files[index] = BatchFile::Bytes(Vec::new());
                }
                used = align(used + n);
            }
            index += 1;
        }
        self.collect(&mut loaded, &mut files).await?;
        // The stock read reports an error, not zero bytes, at the end of a file, so also for an empty one.
        for (file, (path, _)) in files.iter_mut().zip(wanted) {
            if matches!(file, BatchFile::NotRead(_)) {
                let entries = self.scan(path, false).await?;
                if entries.len() == 1 && entries[0].bytes == 0 {
                    *file = BatchFile::Bytes(Vec::new());
                }
            }
        }
        Ok(files)
    }

    /// Write whole files and read every one back from the card. The bytes are uploaded
    /// and checked before the first file is touched. Any failure stops the batch.
    pub(super) async fn write_many(&mut self, files: &[(String, Vec<u8>)]) -> Result<()> {
        // Each file needs its bytes, one spare byte for the read-back, and the shift.
        let need = |data: &[u8]| align(data.len() as u32 + 1);
        require(
            files.iter().all(|(_, data)| {
                data.len() < self.chunk as usize && need(data) + ALIGN <= self.chunk
            }),
            "A file is larger than the batch buffer",
        )?;
        require(self.held, "Many files need a copy profile")?;
        let buffer = self.buffer()?;
        let mut first = 0;
        while first < files.len() {
            let mut block = Vec::new();
            let mut end = first;
            while let Some((_, data)) = files.get(end)
                && block.len() as u32 + need(data) + ALIGN <= self.chunk
            {
                let at = block.len();
                block.extend_from_slice(data);
                block.resize(at + need(data) as usize, 0);
                end += 1;
            }
            let round = &files[first..end];
            if round.iter().any(|(_, data)| !data.is_empty())
                && !self.write_buffer(buffer, &block).await?
            {
                self.call_quiet(self.p.cache, &[]).await?;
            }
            let mut at = buffer;
            for (path, data) in round {
                let opened = self.open_held(path, 1).await?;
                require(
                    opened.is_none(),
                    &format!("Card open failed: {:#x} ({path})", opened.unwrap_or(0)),
                )?;
                if !data.is_empty() {
                    let handle = self.handle.expect("opened");
                    let (status, n) = self
                        .io(self.p.write, &[handle, data.len() as u32, at], true)
                        .await?;
                    require(
                        status == 0 && n as usize == data.len(),
                        &format!("SDK short/error write ({path})"),
                    )?;
                }
                self.close().await?;
                at += need(data);
            }
            // Back from the card in the opposite order and shifted, so no file lands on
            // its own uploaded bytes.
            let mut at = ALIGN;
            let mut places = Vec::new();
            for (path, data) in round.iter().rev().filter(|(_, data)| !data.is_empty()) {
                let opened = self.open_held(path, 0).await?;
                require(
                    opened.is_none(),
                    &format!("Card open failed: {:#x} ({path})", opened.unwrap_or(0)),
                )?;
                let handle = self.handle.expect("opened");
                let size = data.len() as u32 + 1;
                let (status, n) = self
                    .io(self.p.read, &[handle, size, buffer + at], true)
                    .await?;
                require(
                    status == 0 && n as usize == data.len(),
                    &format!("Written file reads back with another size ({path})"),
                )?;
                self.close().await?;
                places.push((at as usize, path, data));
                at += need(data);
            }
            if !places.is_empty() {
                self.call_quiet(self.p.cache, &[]).await?;
                let raw = self.read_buffer(buffer, at).await?;
                for (at, path, data) in places {
                    require(
                        raw[at..at + data.len()] == data[..],
                        &format!("Written file reads back differently ({path})"),
                    )?;
                }
            }
            first = end;
        }
        Ok(())
    }

    /// The files that match any of the patterns, as upper-case paths.
    async fn find(&mut self, patterns: &[String]) -> Result<BTreeSet<String>> {
        let mut found = BTreeSet::new();
        for pattern in patterns {
            let folder = &pattern[..pattern.rfind('\\').map_or(0, |i| i + 1)];
            for entry in self.scan(pattern, false).await? {
                found.insert(format!("{folder}{}", entry.name).to_ascii_uppercase());
            }
        }
        Ok(found)
    }

    /// Delete single files; the first one the camera refuses ends the round. The stock
    /// unlink does not answer for a file that is not there (X-T4 2.12, emulator), so only
    /// files just seen in the directory are given to it. Folders are never seen. Files
    /// the same patterns matched but nobody named must still be there at the end.
    pub(super) async fn delete_many(&mut self, paths: &[String]) -> Result<Response> {
        require(self.held, "Many files need a copy profile")?;
        let patterns = covering_patterns(paths);
        let mut seen = self.find(&patterns).await?;
        let wanted: BTreeSet<_> = paths.iter().map(|p| p.to_ascii_uppercase()).collect();
        let others: Vec<_> = seen.difference(&wanted).cloned().collect();
        let (mut gone, mut refused) = (0, None);
        let mut unlinked = Vec::new();
        for path in paths {
            // Not in the listing: asked for by its own name before it counts as missing.
            if !seen.remove(&path.to_ascii_uppercase()) && self.scan(path, false).await?.is_empty()
            {
                gone += 1;
                continue;
            }
            let base = self.base()?;
            let name = write(base, [path.as_bytes(), b"\0"].concat());
            let arguments = [self.p.completion, base];
            let began = Instant::now();
            let (status, _) = self
                .run_held(vec![name], self.p.unlink, &arguments, false)
                .await?;
            self.receipt.file_us += began.elapsed().as_micros() as u64;
            if status != 0 {
                refused = Some(status);
                break;
            }
            unlinked.push(path);
            gone += 1;
        }
        if !unlinked.is_empty() || refused.is_some() {
            let left = self.find(&patterns).await?;
            for path in others {
                require(
                    left.contains(&path),
                    &format!("Another card file disappeared ({path})"),
                )?;
            }
            for path in unlinked {
                require(
                    !left.contains(&path.to_ascii_uppercase()),
                    &format!("Deleted card file remains visible ({path})"),
                )?;
            }
        }
        Ok(Response::Deleted { gone, refused })
    }
}

/// Few directory patterns that match all the paths and not many other files: names that
/// differ in a digit or two share one with `?` there, as long as the numbers it stands
/// for are at most four times the files wanted.
fn covering_patterns(paths: &[String]) -> Vec<String> {
    let mut shapes = BTreeMap::<_, Vec<&str>>::new();
    for path in paths {
        let (folder, name) = path.rsplit_once('\\').unwrap_or(("", path));
        shapes
            .entry((folder, name.len(), name.rfind('.')))
            .or_default()
            .push(path);
    }
    let mut groups: Vec<_> = shapes.into_values().collect();
    let mut patterns = Vec::new();
    while let Some(group) = groups.pop() {
        let mut pattern = group[0].to_owned().into_bytes();
        let differs = |i: usize| {
            group
                .iter()
                .any(|p| p.as_bytes()[i] != group[0].as_bytes()[i])
        };
        let places: Vec<_> = (0..pattern.len()).filter(|&i| differs(i)).collect();
        if 10usize.saturating_pow(places.len() as u32) <= 4 * group.len() {
            for i in places {
                pattern[i] = b'?';
            }
            patterns.push(String::from_utf8(pattern).expect("ASCII path"));
        } else {
            let mut parts = BTreeMap::<u8, Vec<&str>>::new();
            for path in group {
                parts
                    .entry(path.as_bytes()[places[0]])
                    .or_default()
                    .push(path);
            }
            groups.extend(parts.into_values());
        }
    }
    patterns.sort();
    patterns
}

#[cfg(test)]
mod covering_pattern_tests {
    use super::covering_patterns;

    fn cover(names: &[&str]) -> Vec<String> {
        let paths: Vec<_> = names.iter().map(|n| format!("A:\\{n}")).collect();
        covering_patterns(&paths)
    }

    #[test]
    fn numbered_names_share_a_pattern_and_others_keep_their_own() {
        let many: Vec<_> = (0..60).map(|i| format!("DATA{i:04}.BIN")).collect();
        let many: Vec<_> = many.iter().map(|n| &n[..]).collect();
        assert_eq!(cover(&many), ["A:\\DATA00??.BIN"]);
        assert_eq!(cover(&many[..3]), ["A:\\DATA000?.BIN"]);
        // Two of a thousand photos: never a pattern that lists them all.
        let photos = [
            "DCIM\\100_FUJI\\DSCF0001.JPG",
            "DCIM\\100_FUJI\\DSCF0900.JPG",
        ];
        assert_eq!(cover(&photos), photos.map(|n| format!("A:\\{n}")));
        assert_eq!(
            cover(&[
                "CURVE.BIN",
                "DATA0001.BIN",
                "DATA0002.BIN",
                "DATA0003.BIN",
                "X\\CURVE.BIN"
            ]),
            ["A:\\CURVE.BIN", "A:\\DATA000?.BIN", "A:\\X\\CURVE.BIN"]
        );
        assert_eq!(cover(&["A.BIN", "A.BIN"]), ["A:\\A.BIN"]);
        assert!(cover(&[]).is_empty());
    }
}
