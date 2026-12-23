//! Windows: hosting needs admin, because Windows drops input that a non-admin Apollo sends to admin windows
//! (games with anti-cheat). Port of Python's ensure_admin.

#[cfg(windows)]
pub fn is_admin() -> bool {
    unsafe { windows::Win32::UI::Shell::IsUserAnAdmin().as_bool() }
}

#[cfg(not(windows))]
pub fn is_admin() -> bool {
    true
}

/// Start another copy of this exe elevated, with the same arguments. False if the user declined the UAC prompt
/// (or it failed): keep running as we are. The caller must clean up its children and exit on true.
#[cfg(windows)]
pub fn relaunch_elevated() -> bool {
    use windows::core::{w, HSTRING};
    use windows::Win32::UI::Shell::ShellExecuteW;
    use windows::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL;

    let Ok(exe) = std::env::current_exe() else { return false };
    let args: Vec<String> = std::env::args().skip(1).map(|a| format!("\"{a}\"")).collect();
    let r = unsafe {
        ShellExecuteW(None, w!("runas"), &HSTRING::from(exe.as_os_str()), &HSTRING::from(args.join(" ")), None, SW_SHOWNORMAL)
    };
    r.0 as isize > 32
}

#[cfg(not(windows))]
pub fn relaunch_elevated() -> bool {
    false
}

/// Run `program` with `params` elevated (one UAC prompt), without waiting. False if declined or it failed.
#[cfg(windows)]
pub fn run_elevated(program: &str, params: &str) -> bool {
    use windows::core::{w, HSTRING};
    use windows::Win32::UI::Shell::ShellExecuteW;
    use windows::Win32::UI::WindowsAndMessaging::SW_HIDE;

    let r = unsafe { ShellExecuteW(None, w!("runas"), &HSTRING::from(program), &HSTRING::from(params), None, SW_HIDE) };
    r.0 as isize > 32
}

#[cfg(not(windows))]
pub fn run_elevated(_program: &str, _params: &str) -> bool {
    false
}

/// The signed-in user's normal rights (those of the desktop, Explorer) on this thread, until this is dropped.
#[cfg(windows)]
struct UserRights;

#[cfg(windows)]
impl UserRights {
    fn take() -> windows::core::Result<UserRights> {
        use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
        use windows::Win32::Foundation::HANDLE;
        use windows::Win32::Security::{ImpersonateLoggedOnUser, TOKEN_DUPLICATE, TOKEN_QUERY};
        use windows::Win32::System::Threading::{OpenProcess, OpenProcessToken, PROCESS_QUERY_LIMITED_INFORMATION};
        use windows::Win32::UI::WindowsAndMessaging::{GetShellWindow, GetWindowThreadProcessId};
        unsafe {
            let mut pid = 0; // stays 0 without a desktop, and then OpenProcess says no
            GetWindowThreadProcessId(GetShellWindow(), Some(&mut pid));
            let desktop = OwnedHandle::from_raw_handle(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid)?.0);
            let mut token = HANDLE::default();
            OpenProcessToken(HANDLE(desktop.as_raw_handle()), TOKEN_QUERY | TOKEN_DUPLICATE, &mut token)?;
            let token = OwnedHandle::from_raw_handle(token.0);
            ImpersonateLoggedOnUser(HANDLE(token.as_raw_handle()))?;
        }
        Ok(UserRights)
    }
}

#[cfg(windows)]
impl Drop for UserRights {
    fn drop(&mut self) {
        if unsafe { windows::Win32::Security::RevertToSelf() }.is_err() {
            std::process::abort(); // as Windows' documentation asks: nobody knows whose rights the rest would run with
        }
    }
}

/// Runs `f`, also as administrator, with only the signed-in user's normal rights. If those can't be had, `f` doesn't run.
pub fn with_user_rights<T>(f: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
    #[cfg(windows)]
    let _rights = is_admin().then(UserRights::take).transpose().map_err(|e| format!("Solinear runs as administrator there and couldn't switch to the user's rights: {e}"))?;
    f()
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;

    #[test]
    fn the_users_rights_are_on_this_thread_only_until_dropped() {
        use windows::Win32::{Foundation::{CloseHandle, HANDLE}, Security::TOKEN_QUERY, System::Threading::{GetCurrentThread, OpenThreadToken}};
        let on = || unsafe {
            let mut t = HANDLE::default();
            OpenThreadToken(GetCurrentThread(), TOKEN_QUERY, true, &mut t).map(|()| CloseHandle(t)).is_ok()
        };
        let rights = UserRights::take().unwrap();
        assert!(on(), "a received file would be written as administrator");
        drop(rights);
        assert!(!on(), "the thread kept the user's rights: later work as administrator would fail");
    }
}
