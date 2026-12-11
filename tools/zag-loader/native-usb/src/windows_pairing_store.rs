//! Windows backing for the shared pairing recovery journal. Pairing records
//! contain private keys. Protect each file with current-user DPAPI, including
//! the journal that decides what may be recovered.

use std::{
    ffi::c_void,
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    mem::size_of,
    os::windows::{ffi::OsStrExt, fs::{MetadataExt, OpenOptionsExt}, io::AsRawHandle},
    path::Path,
    ptr,
};

#[path = "../../windows/pairing_files.rs"]
mod pairing_files;

use pairing_files::{open_regular, LocalFree, OPEN_REPARSE_POINT};
pub use pairing_files::create_private_dir;

fn binding(path: &Path) -> io::Result<String> {
    let name = path.file_name().and_then(|v| v.to_str()).ok_or(io::ErrorKind::InvalidInput)?;
    let name = name.strip_suffix(".journal.next").map(|key| format!("{key}.journal"))
        .unwrap_or_else(|| name.to_owned());
    Ok(format!("app.zagstore.loader/pairing/v1/{name}"))
}

pub fn open_lock(path: &Path) -> io::Result<File> {
    open_regular(path, true, true)
}

pub fn write_private(path: &Path, bytes: &[u8]) -> io::Result<()> {
    pairing_files::write_private(path, &binding(path)?, bytes)
}

pub fn read_private(path: &Path, limit: u64) -> io::Result<Vec<u8>> {
    pairing_files::read_private(path, &binding(path)?, limit)
}

pub fn replace(source: &Path, target: &Path) -> io::Result<()> {
    pairing_files::commit(source, target, true)
}

#[repr(C)]
struct SecurityAttributes {
    size: u32,
    descriptor: *mut c_void,
    inherit_handle: i32,
}

#[repr(C)]
struct TokenUser {
    sid: *mut c_void,
    attributes: u32,
}

#[link(name = "advapi32")]
unsafe extern "system" {
    fn GetTokenInformation(token: *mut c_void, kind: u32, output: *mut c_void,
                           length: u32, required: *mut u32) -> i32;
    fn ConvertSidToStringSidW(sid: *mut c_void, string: *mut *mut u16) -> i32;
    fn ConvertStringSecurityDescriptorToSecurityDescriptorW(input: *const u16, version: u32,
        descriptor: *mut *mut c_void, size: *mut u32) -> i32;
}

#[link(name = "kernel32")]
unsafe extern "system" {
    fn CreateFileW(name: *const u16, access: u32, share: u32, security: *mut SecurityAttributes,
                   disposition: u32, flags: u32, template: *mut c_void) -> *mut c_void;
    fn lstrlenW(input: *const u16) -> i32;
    fn GetVolumeInformationByHandleW(file: *mut c_void, volume_name: *mut u16,
        volume_name_size: u32, serial: *mut u32, max_component: *mut u32,
        flags: *mut u32, file_system: *mut u16, file_system_size: u32) -> i32;
}

struct Allocated(*mut c_void);

impl Drop for Allocated {
    fn drop(&mut self) {
        if !self.0.is_null() { unsafe { LocalFree(self.0) }; }
    }
}

/// An exported compatibility record must be readable as a plist by the caller.
/// Give the current user and SYSTEM access at file creation, regardless of the
/// parent directory's inherited permissions, and refuse any existing file.
pub fn write_owner_file(path: &Path, bytes: &[u8]) -> io::Result<()> {
    use std::os::windows::io::FromRawHandle;
    let leaf = path.file_name().and_then(|name| name.to_str()).ok_or(io::ErrorKind::InvalidInput)?;
    let reserved = leaf.split('.').next().unwrap_or("").trim_end().to_ascii_uppercase();
    if !path.is_absolute() || leaf.ends_with(['.', ' ']) ||
        leaf.chars().any(|c| c.is_control() || r#"<>:"/\|?*"#.contains(c)) ||
        ["CON", "NUL", "PRN", "AUX", "CONIN$", "CONOUT$"].contains(&reserved.as_str()) ||
        ((reserved.starts_with("COM") || reserved.starts_with("LPT")) &&
            reserved[3..].chars().count() == 1 && "0123456789¹²³".contains(&reserved[3..])) {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let parent = fs::canonicalize(path.parent().ok_or(io::ErrorKind::InvalidInput)?)?;
    let directory = OpenOptions::new().read(true).share_mode(1 | 2)
        .custom_flags(0x0200_0000 | OPEN_REPARSE_POINT).open(&parent)?;
    let metadata = directory.metadata()?;
    if !metadata.is_dir() || metadata.file_attributes() & pairing_files::REPARSE_POINT != 0 {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    let path = parent.join(leaf);
    let name: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
    // Windows process-token pseudo handle. Query the effective user's SID
    // without opening an inheritable token handle.
    let token = (-4isize) as *mut c_void;
    let mut required = 0;
    unsafe { GetTokenInformation(token, 1, ptr::null_mut(), 0, &mut required) };
    if required < size_of::<TokenUser>() as u32 || required > 4096 {
        return Err(io::Error::last_os_error());
    }
    let mut buffer = vec![0usize; (required as usize).div_ceil(size_of::<usize>())];
    if unsafe { GetTokenInformation(token, 1, buffer.as_mut_ptr().cast(), required, &mut required) } == 0 {
        return Err(io::Error::last_os_error());
    }
    let user = unsafe { &*buffer.as_ptr().cast::<TokenUser>() };
    let mut sid_text: *mut u16 = ptr::null_mut();
    if unsafe { ConvertSidToStringSidW(user.sid, &mut sid_text) } == 0 {
        return Err(io::Error::last_os_error());
    }
    let _sid_owner = Allocated(sid_text.cast());
    let sid_length = unsafe { lstrlenW(sid_text) } as usize;
    let sid = String::from_utf16(unsafe { std::slice::from_raw_parts(sid_text, sid_length) })
        .map_err(|_| io::ErrorKind::InvalidData)?;
    let sddl: Vec<u16> = format!("D:P(A;;GA;;;SY)(A;;GA;;;{sid})").encode_utf16().chain([0]).collect();
    let mut descriptor = Allocated(ptr::null_mut());
    if unsafe { ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.as_ptr(), 1, &mut descriptor.0, ptr::null_mut()) } == 0 {
        return Err(io::Error::last_os_error());
    }
    let mut security = SecurityAttributes { size: size_of::<SecurityAttributes>() as u32,
        descriptor: descriptor.0, inherit_handle: 0 };
    let file_access = 0x4000_0000 | 0x80; // GENERIC_WRITE | FILE_READ_ATTRIBUTES
    let handle = unsafe { CreateFileW(name.as_ptr(), file_access, 0, &mut security, 1, OPEN_REPARSE_POINT, ptr::null_mut()) };
    if handle == (-1isize) as *mut c_void {
        return Err(io::Error::last_os_error());
    }
    let mut output = unsafe { File::from_raw_handle(handle.cast()) };
    let mut flags = 0;
    let result = unsafe { GetVolumeInformationByHandleW(output.as_raw_handle().cast(),
        ptr::null_mut(), 0, ptr::null_mut(), ptr::null_mut(), &mut flags, ptr::null_mut(), 0) };
    if result == 0 || flags & 0x8 == 0 { // FILE_PERSISTENT_ACLS
        let error = if result == 0 { io::Error::last_os_error() } else {
            io::Error::new(io::ErrorKind::PermissionDenied, "Pairing export requires a filesystem with persistent ACLs")
        };
        drop(output);
        let _ = fs::remove_file(path);
        return Err(error);
    }
    if let Err(error) = output.write_all(bytes).and_then(|_| output.sync_all()) {
        drop(output);
        let _ = fs::remove_file(path);
        return Err(error);
    }
    Ok(())
}

pub fn read_owner_input(path: &Path, limit: usize) -> io::Result<Vec<u8>> {
    let mut file = open_regular(path, false, false)?;
    let before = file.metadata()?.len();
    if before == 0 || before > limit as u64 {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let mut bytes = Vec::with_capacity(before as usize);
    Read::by_ref(&mut file).take(before + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 != before {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(bytes)
}
