//! Ownership adapters for optional card file capabilities. Operations run in Rust.
use super::*;
use fujimod_camera_mount::harness::MountHarness;
use fujimod_catalog::ReferenceCatalog;
use usb::operations::card::{self, FirmwareCard, Request, Response};

fn profile(raw: &str) -> PyResult<FirmwareCard> {
    serde_json::from_str(raw).map_err(|e| PyValueError::new_err(e.to_string()))
}
impl AsyncSession {
    async fn card(&self, capability: FirmwareCard, request: Request) -> PyResult<Response> {
        let limits = self.limits.memory;
        self.with(move |session| {
            Box::pin(async move { card::execute(session, limits, &capability, request).await })
        })
        .await
    }

    async fn copy(
        &self,
        capability: String,
        copy: String,
        request: Request,
    ) -> PyResult<(Response, String)> {
        let capability = profile(&capability)?;
        let copy: card::CopyProfile =
            serde_json::from_str(&copy).map_err(|e| PyValueError::new_err(e.to_string()))?;
        let limits = self.limits.memory;
        let (response, receipt) = self
            .with(move |session| {
                Box::pin(async move {
                    card::execute_copy(session, limits, &capability, &copy, request).await
                })
            })
            .await?;
        let receipt =
            serde_json::to_string(&receipt).map_err(|e| PyRuntimeError::new_err(e.to_string()))?;
        Ok((response, receipt))
    }

    async fn mount(&self, request: Request) -> PyResult<Response> {
        let slot = self.mount.clone();
        let limits = self.limits.memory;
        self.with(move |session| {
            Box::pin(async move {
                let mut helper = slot
                    .lock()
                    .map_err(|_| usb::Error::Card("Mount helper state is poisoned".into()))?
                    .take()
                    .ok_or_else(|| usb::Error::Card("Mount helper is not installed".into()))?;
                let result = helper.execute(session, limits, request).await;
                *slot
                    .lock()
                    .map_err(|_| usb::Error::Card("Mount helper state is poisoned".into()))? =
                    Some(helper);
                result
            })
        })
        .await
    }
}
#[pymethods]
impl AsyncSession {
    /// List matching files on SD0 with the selected firmware capability.
    async fn card_list(&self, capability: String, pattern: String) -> PyResult<String> {
        match self
            .card(profile(&capability)?, Request::List { pattern })
            .await?
        {
            Response::Entries(entries) => {
                serde_json::to_string(&entries).map_err(|e| PyRuntimeError::new_err(e.to_string()))
            }
            _ => unreachable!("list response"),
        }
    }
    /// List files and subfolders of one folder (`A:\\` or `A:\\DIR`) as JSON entries with `directory` and
    /// `read_only` flags, with the same stock card capability as `card_list`.
    async fn card_directory(&self, capability: String, path: String) -> PyResult<String> {
        match self
            .card(profile(&capability)?, Request::ReadDirectory { path })
            .await?
        {
            Response::Directory(entries) => {
                serde_json::to_string(&entries).map_err(|e| PyRuntimeError::new_err(e.to_string()))
            }
            _ => unreachable!("directory response"),
        }
    }
    /// Read through EOF, refusing files above the explicit limit. With `expected_bytes`
    /// (1..=max_bytes) the read stops after exactly that many bytes without the
    /// end-of-file probe, and fewer bytes arriving is an error.
    #[pyo3(signature = (capability, path, max_bytes, expected_bytes=None))]
    async fn card_read(
        &self,
        capability: String,
        path: String,
        max_bytes: u32,
        expected_bytes: Option<u32>,
    ) -> PyResult<Py<PyBytes>> {
        match self
            .card(
                profile(&capability)?,
                Request::Read {
                    path,
                    max_bytes,
                    expected_bytes,
                },
            )
            .await?
        {
            Response::Bytes(data) => Ok(bytes(data)),
            _ => unreachable!("read response"),
        }
    }
    /// Write a file through the selected backend, then close it.
    async fn card_write(&self, capability: String, path: String, data: Vec<u8>) -> PyResult<()> {
        self.card(profile(&capability)?, Request::Write { path, data })
            .await?;
        Ok(())
    }
    /// `card_read` through a large heap buffer and E1 pieces, as described by the JSON
    /// copy profile. Returns the bytes and a JSON receipt with counts and times.
    #[pyo3(signature = (capability, copy, path, max_bytes, expected_bytes=None))]
    async fn card_copy_read(
        &self,
        capability: String,
        copy: String,
        path: String,
        max_bytes: u32,
        expected_bytes: Option<u32>,
    ) -> PyResult<(Py<PyBytes>, String)> {
        let request = Request::Read {
            path,
            max_bytes,
            expected_bytes,
        };
        match self.copy(capability, copy, request).await? {
            (Response::Bytes(data), receipt) => Ok((bytes(data), receipt)),
            _ => unreachable!("read response"),
        }
    }
    /// `card_write` through a large heap buffer filled by E0 pieces; returns the receipt.
    async fn card_copy_write(
        &self,
        capability: String,
        copy: String,
        path: String,
        data: Vec<u8>,
    ) -> PyResult<String> {
        let (_, receipt) = self
            .copy(capability, copy, Request::Write { path, data })
            .await?;
        Ok(receipt)
    }
    /// Read many small files (path, most bytes) with one borrow and as few transfers as
    /// they fit. Returns per file the bytes, or None and the reason, and the receipt.
    async fn card_copy_read_many(
        &self,
        capability: String,
        copy: String,
        files: Vec<(String, u32)>,
    ) -> PyResult<(Vec<(Option<Py<PyBytes>>, String)>, String)> {
        let request = Request::ReadMany { files };
        match self.copy(capability, copy, request).await? {
            (Response::Files(files), receipt) => Ok((
                files
                    .into_iter()
                    .map(|file| match file {
                        card::BatchFile::Bytes(data) => (Some(bytes(data)), String::new()),
                        card::BatchFile::NotOpened(status) => {
                            (None, format!("Card open failed: {status:#x}"))
                        }
                        card::BatchFile::NotRead(status) => {
                            (None, format!("SDK read failed: {status:#x}"))
                        }
                        card::BatchFile::TooLarge => (None, "Too large for a batch".into()),
                    })
                    .collect(),
                receipt,
            )),
            _ => unreachable!("batch read response"),
        }
    }
    /// Write many small files (path, bytes) the same way; each is read back from the
    /// card and compared. Any failure stops the batch.
    async fn card_copy_write_many(
        &self,
        capability: String,
        copy: String,
        files: Vec<(String, Vec<u8>)>,
    ) -> PyResult<String> {
        let (_, receipt) = self
            .copy(capability, copy, Request::WriteMany { files })
            .await?;
        Ok(receipt)
    }
    /// `card_list` with fewer exchanges per entry; needs a copy profile.
    async fn card_copy_list(
        &self,
        capability: String,
        copy: String,
        pattern: String,
    ) -> PyResult<String> {
        match self
            .copy(capability, copy, Request::List { pattern })
            .await?
        {
            (Response::Entries(entries), _) => {
                serde_json::to_string(&entries).map_err(|e| PyRuntimeError::new_err(e.to_string()))
            }
            _ => unreachable!("list response"),
        }
    }
    /// `card_directory` with fewer exchanges per entry; needs a copy profile.
    async fn card_copy_directory(
        &self,
        capability: String,
        copy: String,
        path: String,
    ) -> PyResult<String> {
        match self
            .copy(capability, copy, Request::ReadDirectory { path })
            .await?
        {
            (Response::Directory(entries), _) => {
                serde_json::to_string(&entries).map_err(|e| PyRuntimeError::new_err(e.to_string()))
            }
            _ => unreachable!("directory response"),
        }
    }
    /// `card_delete` with fewer exchanges; needs a copy profile.
    async fn card_copy_delete(
        &self,
        capability: String,
        copy: String,
        path: String,
    ) -> PyResult<()> {
        self.copy(capability, copy, Request::Delete { path })
            .await?;
        Ok(())
    }
    /// Delete single files by exact name with one borrow. Returns how many of them, from
    /// the first on, are off the card, why the next one was refused, and the receipt.
    async fn card_copy_delete_many(
        &self,
        capability: String,
        copy: String,
        paths: Vec<String>,
    ) -> PyResult<(usize, String, String)> {
        match self
            .copy(capability, copy, Request::DeleteMany { paths })
            .await?
        {
            (Response::Deleted { gone, refused }, receipt) => Ok((
                gone,
                refused
                    .map(|status| format!("Card unlink failed: {status:#x}"))
                    .unwrap_or_default(),
                receipt,
            )),
            _ => unreachable!("batch delete response"),
        }
    }
    async fn card_delete(&self, capability: String, path: String) -> PyResult<()> {
        self.card(profile(&capability)?, Request::Delete { path })
            .await?;
        Ok(())
    }

    /// Allocate and load the mounted firmware's owned file helper.
    #[pyo3(signature = (capability, bulk=None))]
    async fn mount_install(&self, capability: String, bulk: Option<String>) -> PyResult<()> {
        let capability = profile(&capability)?;
        let bulk = match bulk {
            Some(raw) => serde_json::from_str(&raw)
                .map_err(|error| PyValueError::new_err(error.to_string()))?,
            None => ReferenceCatalog::bundled()
                .map_err(PyRuntimeError::new_err)?
                .resolve_firmware(&capability.firmware_id)
                .map_err(PyRuntimeError::new_err)?
                .bulk
                .ok_or_else(|| PyRuntimeError::new_err("Selected firmware has no bulk profile"))?,
        };
        let slot = self.mount.clone();
        let limits = self.limits.memory;
        self.with(move |session| {
            Box::pin(async move {
                let installed = slot
                    .lock()
                    .map_err(|_| usb::Error::Card("Mount helper state is poisoned".into()))?
                    .is_some();
                if installed {
                    return Err(usb::Error::Card("Mount helper is already installed".into()));
                }
                let helper = MountHarness::install(session, limits, &bulk, &capability).await?;
                *slot
                    .lock()
                    .map_err(|_| usb::Error::Card("Mount helper state is poisoned".into()))? =
                    Some(helper);
                Ok(())
            })
        })
        .await
    }

    async fn mount_list(&self, path: String) -> PyResult<String> {
        match self.mount(Request::ReadDirectory { path }).await? {
            Response::Directory(entries) => {
                serde_json::to_string(&entries).map_err(|e| PyRuntimeError::new_err(e.to_string()))
            }
            _ => unreachable!("directory response"),
        }
    }

    async fn mount_read(&self, path: String, offset: u32, size: u32) -> PyResult<Py<PyBytes>> {
        match self.mount(Request::ReadAt { path, offset, size }).await? {
            Response::Bytes(data) => Ok(bytes(data)),
            _ => unreachable!("read response"),
        }
    }

    async fn mount_write_at(&self, path: String, offset: u32, data: Vec<u8>) -> PyResult<()> {
        self.mount(Request::WriteAt { path, offset, data }).await?;
        Ok(())
    }

    async fn mount_create(&self, path: String) -> PyResult<()> {
        self.mount(Request::Create { path }).await?;
        Ok(())
    }

    async fn mount_shrink(&self, path: String, size: u32) -> PyResult<()> {
        self.mount(Request::Shrink { path, size }).await?;
        Ok(())
    }

    async fn mount_delete(&self, path: String) -> PyResult<()> {
        self.mount(Request::Delete { path }).await?;
        Ok(())
    }

    async fn mount_unload(&self) -> PyResult<()> {
        let slot = self.mount.clone();
        let limits = self.limits.memory;
        self.with(move |session| {
            Box::pin(async move {
                let helper = slot
                    .lock()
                    .map_err(|_| usb::Error::Card("Mount helper state is poisoned".into()))?
                    .take();
                match helper {
                    Some(helper) => helper.unload(session, limits).await,
                    None => Ok(()),
                }
            })
        })
        .await
    }
}
