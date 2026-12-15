//! Current-user DPAPI and atomic file operations for device pairing state.

use std::{
    ffi::c_void,
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    os::windows::{ffi::OsStrExt, fs::{MetadataExt, OpenOptionsExt}},
    path::Path,
    ptr,
};

pub const REPARSE_POINT: u32 = 0x400;
pub const OPEN_REPARSE_POINT: u32 = 0x0020_0000;
const UI_FORBIDDEN: u32 = 1;
const DPAPI_OVERHEAD: u64 = 64 * 1024;

#[repr(C)]
struct Blob {
    size: u32,
    data: *mut u8,
}

impl Blob {
    fn borrow(bytes: &[u8]) -> Self {
        Self { size: bytes.len().try_into().expect("bounded DPAPI input"), data: bytes.as_ptr().cast_mut() }
    }
}

#[link(name = "crypt32")]
unsafe extern "system" {
    fn CryptProtectData(data: *const Blob, description: *const u16, entropy: *const Blob,
                        reserved: *const c_void, prompt: *const c_void, flags: u32, output: *mut Blob) -> i32;
    fn CryptUnprotectData(data: *const Blob, description: *mut *mut u16, entropy: *const Blob,
                          reserved: *const c_void, prompt: *const c_void, flags: u32, output: *mut Blob) -> i32;
}

#[link(name = "kernel32")]
unsafe extern "system" {
    pub fn LocalFree(memory: *mut c_void) -> *mut c_void;
    fn MoveFileExW(source: *const u16, target: *const u16, flags: u32) -> i32;
}

fn protect(data: &[u8], binding: &str, encrypt: bool, limit: u64) -> io::Result<Vec<u8>> {
    let entropy = Blob::borrow(binding.as_bytes());
    let input = Blob::borrow(data);
    let mut output = Blob { size: 0, data: ptr::null_mut() };
    let success = unsafe {
        if encrypt {
            CryptProtectData(&input, ptr::null(), &entropy, ptr::null(), ptr::null(), UI_FORBIDDEN, &mut output)
        } else {
            CryptUnprotectData(&input, ptr::null_mut(), &entropy, ptr::null(), ptr::null(), UI_FORBIDDEN, &mut output)
        }
    };
    if success == 0 {
        return Err(io::Error::last_os_error());
    }
    let result = if !output.data.is_null() && output.size > 0 && u64::from(output.size) <= limit {
        Ok(unsafe { std::slice::from_raw_parts(output.data, output.size as usize) }.to_vec())
    } else {
        Err(io::Error::new(io::ErrorKind::InvalidData, "Invalid DPAPI output"))
    };
    if !output.data.is_null() {
        if !encrypt {
            for i in 0..output.size as usize {
                unsafe { ptr::write_volatile(output.data.add(i), 0) };
            }
        }
        unsafe { LocalFree(output.data.cast()) };
    }
    result
}

pub fn create_private_dir(path: &Path) -> io::Result<()> {
    match fs::create_dir(path) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
        Err(error) => return Err(error),
    }
    let metadata = fs::symlink_metadata(path)?;
    if !metadata.is_dir() || metadata.file_attributes() & REPARSE_POINT != 0 {
        return Err(io::Error::new(io::ErrorKind::PermissionDenied, "Pairing directory is redirected"));
    }
    Ok(())
}

pub fn open_regular(path: &Path, write: bool, create: bool) -> io::Result<File> {
    let file = OpenOptions::new().read(!write || create).write(write).create(create).create_new(write && !create)
        .share_mode(if write { 1 | 2 } else { 1 }).custom_flags(OPEN_REPARSE_POINT).open(path)?;
    let metadata = file.metadata()?;
    if !metadata.is_file() || metadata.file_attributes() & REPARSE_POINT != 0 {
        return Err(io::Error::new(io::ErrorKind::PermissionDenied, "Pairing entry is redirected"));
    }
    Ok(file)
}

pub fn write_private(path: &Path, binding: &str, bytes: &[u8]) -> io::Result<()> {
    let protected = protect(bytes, binding, true, bytes.len() as u64 + DPAPI_OVERHEAD)?;
    let mut file = open_regular(path, true, false)?;
    if let Err(error) = file.write_all(&protected).and_then(|_| file.sync_all()) {
        drop(file);
        let _ = fs::remove_file(path);
        return Err(error);
    }
    Ok(())
}

pub fn read_private(path: &Path, binding: &str, limit: u64) -> io::Result<Vec<u8>> {
    let protected_limit = limit + DPAPI_OVERHEAD;
    let mut encrypted = Vec::new();
    open_regular(path, false, false)?.take(protected_limit + 1).read_to_end(&mut encrypted)?;
    if encrypted.len() as u64 > protected_limit {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "Pairing entry is oversized"));
    }
    protect(&encrypted, binding, false, limit)
}

pub fn commit(source: &Path, target: &Path, replace: bool) -> io::Result<()> {
    let wide = |path: &Path| path.as_os_str().encode_wide().chain([0]).collect::<Vec<_>>();
    let source = wide(source);
    let target = wide(target);
    if unsafe { MoveFileExW(source.as_ptr(), target.as_ptr(), u32::from(replace) | 0x8) } == 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}
