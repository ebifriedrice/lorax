//! Error type and its Elixir encoding.

use loro::{LoroEncodeError, LoroError};
use rustler::{Atom, Encoder, Env, Term};

use crate::atoms;

/// Error returned by every fallible NIF. Encodes as a `%Lorax.Error{kind, message}` struct,
/// so `Result<T, LoraxError>` becomes `{:ok, t}` / `{:error, %Lorax.Error{}}` on the BEAM side.
#[derive(Debug, Clone)]
pub struct LoraxError {
    pub kind: &'static str,
    pub message: String,
}

pub type LoraxResult<T> = Result<T, LoraxError>;

impl LoraxError {
    pub fn new(kind: &'static str, message: impl Into<String>) -> Self {
        Self {
            kind,
            message: message.into(),
        }
    }

    pub fn invalid_argument(message: impl Into<String>) -> Self {
        Self::new("invalid_argument", message)
    }

    pub fn not_found(message: impl Into<String>) -> Self {
        Self::new("not_found", message)
    }
}

impl Encoder for LoraxError {
    fn encode<'a>(&self, env: Env<'a>) -> Term<'a> {
        let kind = Atom::from_str(env, self.kind).unwrap_or_else(|_| atoms::error());
        let keys = [
            atoms::struct_().to_term(env),
            atoms::exception().to_term(env),
            atoms::kind().to_term(env),
            atoms::message().to_term(env),
        ];
        let values = [
            atoms::lorax_error().to_term(env),
            atoms::true_().to_term(env),
            kind.to_term(env),
            crate::binary::str_to_term(env, &self.message),
        ];
        Term::map_from_term_arrays(env, &keys, &values).expect("distinct error struct keys")
    }
}

impl From<LoroError> for LoraxError {
    fn from(err: LoroError) -> Self {
        if err.memory_limit_info().is_some() {
            return Self::new("memory_limit_exceeded", err.to_string());
        }
        let kind = match &err {
            LoroError::DecodeVersionVectorError
            | LoroError::DecodeError(_)
            | LoroError::DecodeDataCorruptionError
            | LoroError::DecodeChecksumMismatchError
            | LoroError::IncompatibleFutureEncodingError(_) => "decode",
            LoroError::NotFoundError(_) | LoroError::FrontiersNotFound(_) => "not_found",
            LoroError::OutOfBound { .. } | LoroError::EndIndexLessThanStartIndex { .. } => {
                "out_of_bound"
            }
            LoroError::ArgErr(_)
            | LoroError::InvalidRootContainerName
            | LoroError::InvalidPeerID
            | LoroError::InvalidJsonSchema
            | LoroError::UTF8InUnicodeCodePoint { .. }
            | LoroError::UTF16InUnicodeCodePoint { .. } => "invalid_argument",
            LoroError::TreeError(_) => "tree",
            LoroError::ContainerDeleted { .. } => "container_deleted",
            LoroError::MisuseDetachedContainer { .. }
            | LoroError::ReattachAttachedContainer
            | LoroError::EditWhenDetached => "detached",
            LoroError::ImportWhenInTxn
            | LoroError::ImportUpdatesThatDependsOnOutdatedVersion
            | LoroError::SwitchToVersionBeforeShallowRoot => "import",
            LoroError::UnmatchedContext { .. }
            | LoroError::UsedOpID { .. }
            | LoroError::ConcurrentOpsWithSamePeerID { .. } => "peer_conflict",
            LoroError::LockError
            | LoroError::DuplicatedTransactionError
            | LoroError::TransactionError(_)
            | LoroError::AutoCommitNotStarted => "transaction",
            LoroError::UndoInvalidIdSpan(_)
            | LoroError::UndoWithDifferentPeerId { .. }
            | LoroError::UndoGroupAlreadyStarted => "undo",
            _ => "unknown",
        };
        Self::new(kind, err.to_string())
    }
}

impl From<LoroEncodeError> for LoraxError {
    fn from(err: LoroEncodeError) -> Self {
        let kind = match &err {
            LoroEncodeError::FrontiersNotFound(_) => "not_found",
            LoroEncodeError::DecodeError(_) => "decode",
            _ => "encode",
        };
        Self::new(kind, err.to_string())
    }
}

impl From<rustler::Error> for LoraxError {
    fn from(err: rustler::Error) -> Self {
        Self::invalid_argument(format!("invalid argument: {err:?}"))
    }
}
