//! Functions to convert between internal error types and the error types exposed by ndc-sdk.

use ndc_sdk::connector::{self, ErrorResponse};

use crate::state::PoolAcquisitionError;

/// Convert an error from [query_engine_execution] to [ErrorResponse].
pub fn execution_error_to_response(error: query_engine_execution::error::Error) -> ErrorResponse {
    use query_engine_execution::error::*;
    match error {
        Error::Query(query_error) => match &query_error {
            QueryError::VariableNotFound(_) => {
                connector::QueryError::new_invalid_request(&query_error.to_string()).into()
            }
            QueryError::NotSupported(_) => {
                connector::QueryError::new_unsupported_operation(&query_error.to_string()).into()
            }
            QueryError::DBError(error) => {
                connector::QueryError::new_unprocessable_content(&database_error_message(error))
                    .into()
            }
            QueryError::DBConstraintError(error) => {
                connector::MutationError::new_constraint_not_met(&database_error_message(error))
                    .into()
            }
            QueryError::MutationConstraintFailed => {
                connector::MutationError::new_constraint_not_met(&query_error.to_string()).into()
            }
        },
        Error::DB(error) => ErrorResponse::new_internal_with_details(serde_json::Value::String(
            database_error_message(&error),
        )),
    }
}

// Preserve the connector's existing error text without exposing PostgreSQL source-line numbers,
// which SQLx 0.9 appends to Display and which can change between server releases.
fn database_error_message(error: &sqlx::Error) -> String {
    error.as_database_error().map_or_else(
        || error.to_string(),
        |error| format!("error returned from database: {}", error.message()),
    )
}

/// Convert an error from [query_engine_translation] to [connector::QueryError].
pub fn translation_error_to_response(
    error: &query_engine_translation::translation::error::Error,
) -> ErrorResponse {
    use query_engine_translation::translation::error::*;
    match error {
        Error::CapabilityNotSupported(_) | Error::NotImplementedYet(_) => {
            connector::QueryError::new_unsupported_operation(&error.to_string()).into()
        }
        _ => connector::QueryError::new_invalid_request(&error.to_string()).into(),
    }
}

pub fn pool_acquisition_error_to_response(error: &PoolAcquisitionError) -> ErrorResponse {
    match error {
        PoolAcquisitionError::MissingRequiredRequestArgument(_)
        | PoolAcquisitionError::InvalidRequestArgument(_)
        | PoolAcquisitionError::UnknownConnectionName(_) => {
            connector::QueryError::new_invalid_request(&error.to_string()).into()
        }
        PoolAcquisitionError::LockError(_) | PoolAcquisitionError::PoolCreationError(_) => {
            ErrorResponse::new_internal_with_details(serde_json::Value::String(error.to_string()))
        }
    }
}
