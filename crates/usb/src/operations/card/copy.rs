//! Card copies through a large heap buffer and the stock bulk pipes.
//!
//! The plain path moves 64 KiB per stock file call and writes camera RAM 256 bytes
//! at a time. A copy instead borrows one large block from the camera's own heap,
//! reads it out in E1 pieces and fills it in E0 pieces. Every address comes from the
//! caller's profile, whose code hashes are proven once per connection. No executable
//! byte is uploaded, and a camera that refuses any step falls back to the plain sizes.
use super::*;
use crate::{
    ff80::{SessionState, commands::diagnostic::DataWriteMode, sequence::SequenceCommand},
    operations::data,
};
use fujimod_catalog_card::CodeCheck;

/// The stock heap: a `malloc(bytes)` / `free(pointer)` pair and where its allocator
/// keeps the top chunk. The dispatcher drops return values, so the block is found by
/// its size, which is different for every request, below the top of the heap.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Heap {
    pub malloc: u32,
    pub free: u32,
    /// Address of the word that points at the top chunk.
    pub top_cell: u32,
    pub begin: u32,
    pub end: u32,
    /// Bytes that must stay available to the firmware while the copy runs.
    pub reserve: u32,
    /// File bytes per stock call; a multiple of the piece size.
    pub buffer_bytes: u32,
}
impl Heap {
    /// How many different request sizes there are, 8 bytes apart: a power of two, and for
    /// a 1 MiB buffer up to an eighth more than the buffer.
    pub(super) fn sizes(&self) -> u32 {
        1 << (self.buffer_bytes / 64).max(1024).ilog2()
    }
}

/// The stock E0 destination descriptor: pointer word and capacity word.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct UploadCells {
    pub pointer: u32,
    pub capacity: u32,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct CopyProfile {
    pub firmware_id: String,
    /// Bytes per E0 transfer. Uploads are padded to whole pieces, which also keeps
    /// them clear of the X-T4's stock driver bug: a transfer of exactly two packets
    /// lands its second packet on top of the first.
    pub piece_bytes: u32,
    /// Bytes per E1 transfer, when it differs from `piece_bytes`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub read_piece_bytes: Option<u32>,
    pub heap: Option<Heap>,
    pub upload: Option<UploadCells>,
    pub code_checks: Vec<CodeCheck>,
}
impl CopyProfile {
    pub(super) fn read_piece(&self) -> u32 {
        self.read_piece_bytes.unwrap_or(self.piece_bytes)
    }
    pub(super) fn validate(&self, capability: &FirmwareCard) -> Result<()> {
        require(
            self.firmware_id == capability.firmware_id,
            "Copy profile is for another firmware",
        )?;
        require(
            [self.piece_bytes, self.read_piece()]
                .into_iter()
                .all(|n| matches!(n, 32..=0x100000) && n.is_power_of_two()),
            "Invalid copy piece size",
        )?;
        if let Some(h) = &self.heap {
            require(
                h.buffer_bytes > 0
                    && h.buffer_bytes <= 1024 * 1024
                    && h.buffer_bytes.is_multiple_of(self.piece_bytes)
                    && h.begin < h.end
                    && h.begin % 4 == 0,
                "Invalid copy heap geometry",
            )?;
        }
        Ok(())
    }
}

/// What one copy did and where its time went (host clock).
#[derive(Clone, Debug, Default, Serialize)]
pub struct CopyReceipt {
    /// The buffer came from the heap; false = the plain 64 KiB pool block.
    pub heap: bool,
    pub buffer_bytes: u32,
    pub file_calls: u32,
    pub polls: u32,
    pub e0_pieces: u32,
    pub e1_pieces: u32,
    pub cpu_written: u32,
    /// Stock file calls, from the request to the seen completion.
    pub file_us: u64,
    /// Directory scans, all steps with their host reads.
    pub scan_us: u64,
    pub e0_us: u64,
    pub e1_us: u64,
    pub total_us: u64,
}

/// Wait before the n-th completion poll: at once first, then backing off to 10 ms.
pub(super) fn poll_delay(polls: u32) -> Duration {
    Duration::from_millis(match polls {
        0..=3 => 0,
        4..=15 => 1,
        16..=40 => 3,
        _ => 10,
    })
}

fn guard(address: u32, bytes: &[u8]) -> Result<SequenceCommand> {
    Ok(SequenceCommand::Read {
        range: range(address, bytes.len() as u32)?,
        expected: Some(bytes.to_vec()),
    })
}

impl Host<'_> {
    /// Fill `address` with `raw` through E0. The caller owns `capacity` bytes there
    /// and has cleaned cached aliases. Returns false, before any write, when the
    /// stock descriptor cannot take it. The destination pointer is borrowed for the
    /// transfer and restored; if it cannot be proven restored the session is fenced.
    pub(super) async fn upload_owned(
        &mut self,
        cells: &UploadCells,
        piece: u32,
        address: u32,
        raw: &[u8],
        capacity: u32,
    ) -> Result<bool> {
        let length = u32::try_from(raw.len()).map_err(|_| Error::InvalidLength)?;
        let padded = length
            .checked_next_multiple_of(piece)
            .ok_or(Error::InvalidLength)?;
        if length == 0 || padded > capacity || !address.is_multiple_of(32) {
            return Ok(false);
        }
        let original = self.read(cells.pointer, 4).await?;
        let stock_capacity = self.read(cells.capacity, 4).await?;
        if u32_at(&original, 0) == 0
            || u32_at(&original, 0) == address
            || u32_at(&stock_capacity, 0) < padded
        {
            return Ok(false);
        }
        let selected = address.to_le_bytes().to_vec();
        let mut bytes = raw.to_vec();
        bytes.resize(padded as usize, 0);
        let sent = async {
            self.session
                .sequence(
                    vec![
                        guard(cells.pointer, &original)?,
                        guard(cells.capacity, &stock_capacity)?,
                        SequenceCommand::Write {
                            address: Address(cells.pointer),
                            bytes: selected.clone(),
                        },
                        guard(cells.pointer, &selected)?,
                    ],
                    self.limits,
                )
                .await?;
            data::upload(
                self.session,
                &bytes,
                NonZeroU32::new(piece).ok_or(Error::InvalidLength)?,
                DataWriteMode::Preserve,
            )
            .await
        }
        .await;
        if self.session.state() == SessionState::Ready {
            let restored = async {
                let now = self.read(cells.pointer, 4).await?;
                if now != original {
                    require(now == selected, "Upload destination changed owner")?;
                    self.write(cells.pointer, &original).await?;
                    self.check(cells.pointer, &original).await?;
                }
                Ok(())
            }
            .await;
            if let Err(error) = restored {
                self.session.invalidate_completion();
                return Err(error);
            }
        }
        sent?;
        Ok(true)
    }
}
