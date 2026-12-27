// Error types serialized across the Tauri command boundary.
// Spec: ENG-1, ENG-2

use serde::Serializer;

#[derive(Debug, thiserror::Error)]
pub enum AtlasError {
    #[error("{0}")]
    Message(String),
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("JSON error: {0}")]
    Json(#[from] serde_json::Error),
}

impl AtlasError {
    pub fn msg(text: impl Into<String>) -> Self {
        Self::Message(text.into())
    }
}

impl serde::Serialize for AtlasError {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_str(&self.to_string())
    }
}

pub type AtlasResult<T> = Result<T, AtlasError>;
