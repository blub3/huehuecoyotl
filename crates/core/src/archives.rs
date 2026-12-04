//! Files inside archives (issue #205): one [`ArchiveLayer`] per library folder, under playback,
//! the media probe and Save, so an archive opened once stays open for the next read.

use std::sync::Arc;

use huehuecoyotl_library::catalog;
use huehuecoyotl_vfs::{ArchiveLayer, ArchiveOptions, LocalSource, Source};

use crate::{CResult, CoreError, ErrorKind, Inner};

impl Inner {
    /// The folder's source with its archives readable, kept while its connection lasts.
    pub(crate) async fn archive_source(self: &Arc<Self>, id: i64) -> CResult<Arc<ArchiveLayer>> {
        let row = self
            .lib
            .read(move |c| catalog::source(c, id))
            .await?
            .ok_or_else(|| CoreError::new(ErrorKind::NotFound, format!("source {id}")))?;
        let raw: Option<Arc<dyn Source>> = if row.kind == "local" {
            None
        } else {
            Some(self.remote_source(id).await?)
        };
        let mut layers = self.archive_layers.lock().unwrap();
        if let Some(l) = layers.get(&id) {
            // A new connection (the old one dropped) gets a new layer.
            let same = match &raw {
                None => true,
                Some(r) => Arc::ptr_eq(l.inner(), r),
            };
            if same {
                return Ok(l.clone());
            }
        }
        let src = raw.unwrap_or_else(|| Arc::new(LocalSource));
        let layer = Arc::new(ArchiveLayer::new(src, ArchiveOptions::default()));
        layers.insert(id, layer.clone());
        Ok(layer)
    }

    /// After a scan: archives are opened again at their next read, since their parts may have
    /// changed.
    pub(crate) fn forget_archives(&self, id: i64) {
        self.archive_layers.lock().unwrap().remove(&id);
    }
}
