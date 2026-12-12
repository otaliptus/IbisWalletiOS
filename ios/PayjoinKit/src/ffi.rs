//! Each handle owns serialized bytes and an optional one-shot response context.
//! No global state or pointers into Swift buffers survive a call.

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;

use super::{Command, Reply, Response, Result};

pub struct Handle {
    data: Vec<u8>,
    pending: Option<Response>,
}

fn perform(operation: impl FnOnce() -> Result<Reply>) -> *mut Handle {
    let result = catch_unwind(AssertUnwindSafe(|| -> Result<_> {
        let reply = operation()?;
        let data = serde_json::to_vec(&reply.value)?;
        Ok(Box::into_raw(Box::new(Handle {
            data,
            pending: reply.response,
        })))
    }));
    match result {
        Ok(Ok(handle)) => handle,
        // Library errors may contain private transaction data.
        _ => ptr::null_mut(),
    }
}

/// # Safety
/// The input must be readable for length bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ibis_pj_run(bytes: *const u8, length: usize) -> *mut Handle {
    if bytes.is_null() || length > 32 * 1024 * 1024 {
        return ptr::null_mut();
    }
    perform(|| {
        // SAFETY: Swift borrows these bytes for this synchronous invocation only.
        let input = unsafe { std::slice::from_raw_parts(bytes, length) };
        let command: Command = serde_json::from_slice(input)?;
        command.execute()
    })
}

/// # Safety
/// The handle is uniquely borrowed. The input must be readable for length bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ibis_pj_respond(
    handle: *mut Handle,
    bytes: *const u8,
    length: usize,
) -> *mut Handle {
    if handle.is_null() || bytes.is_null() || length > 65_536 {
        return ptr::null_mut();
    }
    perform(|| {
        // SAFETY: the owner holds this exchange until the response is consumed.
        let pending = unsafe { &mut *handle }
            .pending
            .take()
            .ok_or("already consumed")?;
        let body = unsafe { std::slice::from_raw_parts(bytes, length) };
        Ok(Reply::local(pending(body)?))
    })
}

/// # Safety
/// The handle is live and length is writable. The pointer expires at ibis_pj_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ibis_pj_bytes(handle: *const Handle, length: *mut usize) -> *const u8 {
    if handle.is_null() || length.is_null() {
        return ptr::null();
    }
    // SAFETY: the caller keeps the handle alive until it copies the data.
    let handle = unsafe { &*handle };
    unsafe { *length = handle.data.len() };
    handle.data.as_ptr()
}

/// # Safety
/// The caller must release each owned handle exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ibis_pj_free(handle: *mut Handle) {
    if !handle.is_null() {
        // SAFETY: this is the pointer allocated by Box::into_raw in perform().
        drop(unsafe { Box::from_raw(handle) });
    }
}
