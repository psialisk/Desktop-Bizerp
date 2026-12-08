!include LogicLib.nsh

# exit code 0 when a process with the app's name exists, 1 when it does not.
# Checking the name (not the path) also catches installs in another folder, and
# keeps this file self-contained: the uninstaller compiles it too and does not
# carry electron-builder's FIND_PROCESS helpers.
!macro ERP_RUNNING _RESULT
  nsExec::Exec `"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "$$n=[IO.Path]::GetFileNameWithoutExtension('${APP_EXECUTABLE_FILENAME}'); if (Get-Process -Name $$n -ErrorAction SilentlyContinue) { exit 0 } else { exit 1 }"`
  Pop ${_RESULT}
!macroend

# Ask a running app to quit (the flag makes it stop its own runtime and exit),
# give it 15 s, then force-close the tree and allow 3 s more. _FAILED is 1 only
# when a process is still around afterwards. An install whose app is not running
# is left untouched: launching it just to pass the flag raced the file
# replacement and flashed "Local service exited".
!macro ERP_CLOSE _DIR _FAILED
  StrCpy ${_FAILED} 0
  ${if} ${FileExists} "${_DIR}\${APP_EXECUTABLE_FILENAME}"
    !insertmacro ERP_RUNNING $R5
    ${if} $R5 == 0
      nsExec::Exec `"$SYSDIR\cmd.exe" /S /C start "" "${_DIR}\${APP_EXECUTABLE_FILENAME}" --quit-for-install`
      Pop $R7
      StrCpy $R6 0
      ${Do}
        Sleep 500
        IntOp $R6 $R6 + 1
        !insertmacro ERP_RUNNING $R5
        ${if} $R5 != 0
          ${Break}
        ${endIf}
        ${if} $R6 == 30
          # Releases before the quit flag ignore it; their runtime is a child of
          # the window process, so closing only the window leaves files locked.
          nsExec::Exec `"$SYSDIR	askkill.exe" /F /T /IM "${APP_EXECUTABLE_FILENAME}"`
          Pop $R7
        ${endIf}
        ${if} $R6 >= 36
          StrCpy ${_FAILED} 1
          ${Break}
        ${endIf}
      ${Loop}
    ${endIf}
  ${endIf}
!macroend

# The app runs PostgreSQL/Nest/Next as detached processes; the window process
# exiting alone leaves their files locked. sysnative reaches 64-bit PowerShell
# from this 32-bit installer, which reports real paths for 64-bit processes.
!macro ERP_STOP_RUNTIME _DIR
  nsExec::Exec `"$WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "Get-Process -ErrorAction SilentlyContinue | Where-Object { $$_.Path -and $$_.Path.StartsWith('${_DIR}\resources\runtime\','CurrentCultureIgnoreCase') } | Stop-Process -Force -ErrorAction SilentlyContinue"`
  Pop $0
!macroend

# Folder of the registered install (empty when there is none). The uninstall
# string is a quoted executable plus arguments, so the quoted part is taken when
# present and the arguments are cut otherwise; InstallLocation is the fallback
# for entries with no usable string. A trailing separator is dropped so the
# folder compares cleanly with $INSTDIR. The registration is removed either way,
# so a stale entry never reaches electron-builder's uninstall step.
!macro ERP_FIND_INSTALL _OUT
  nsExec::ExecToStack `"$WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "$$u='Uninstall ${APP_EXECUTABLE_FILENAME}'; $$dirs=@(); Get-ChildItem 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall','HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue | ForEach-Object { $$cmd=[string]$$_.GetValue('UninstallString'); if ($$cmd -notlike ('*'+$$u+'*')) { return }; $$exe=$$cmd.Trim(); if ($$exe.StartsWith([char]34)) { $$i=$$exe.IndexOf([char]34,1); if ($$i -gt 0) { $$exe=$$exe.Substring(1,$$i-1) } } else { $$i=$$exe.IndexOf(' /'); if ($$i -gt 0) { $$exe=$$exe.Substring(0,$$i) } }; $$d=''; if ($$exe) { $$d=Split-Path -Parent $$exe }; if (-not $$d) { $$d=[string]$$_.GetValue('InstallLocation') }; if ($$d) { $$d=$$d.TrimEnd([char]92); if (Test-Path (Join-Path $$d $$u)) { $$dirs+=$$d } }; Remove-Item $$_.PSPath -Recurse -Force -ErrorAction SilentlyContinue }; if ($$dirs.Count) { $$dirs[0] }"`
  Pop $0
  Pop ${_OUT}
  # Strip the line ending nsExec keeps on the text.
  ${Do}
    StrCpy $R1 ${_OUT} 1 -1
    ${if} $R1 == "$\r"
    ${OrIf} $R1 == "$\n"
    ${OrIf} $R1 == " "
    ${OrIf} $R1 == "$\t"
      StrCpy ${_OUT} ${_OUT} -1
    ${else}
      ${Break}
    ${endIf}
  ${Loop}
!macroend

# Setup replaces an older release in place. electron-builder hands that job to
# the installed uninstaller with an --updated flag, and the 0.4.29 uninstaller
# aborts it and returns 2 (five retries, then setup exits 2 and installs
# nothing). Prepare the registered install here instead, even when the wizard
# targets another folder, so setup copies over a clean tree. %APPDATA% is not
# touched. Only a folder that holds a complete install of ours is removed-an
# unrelated or half-empty target is left for the installer to populate.
!macro ERP_PREPARE_REINSTALL
  !insertmacro ERP_FIND_INSTALL $R2
  ${if} $R2 == ""
    StrCpy $R2 "$INSTDIR"
  ${endIf}
  ${if} ${FileExists} "$R2\Uninstall ${APP_EXECUTABLE_FILENAME}"
  ${andIf} ${FileExists} "$R2\resources\runtime\manifest.json"
    !insertmacro ERP_CLOSE $R2 $R0
    !insertmacro ERP_STOP_RUNTIME $R2
    Sleep 2000
    # $INSTDIR is the installer's working directory; leave it before removing folders.
    SetOutPath "$TEMP"
    RMDir /r "$R2"
    ${if} $R2 != $INSTDIR
    ${andIf} ${FileExists} "$INSTDIR\resources\runtime\manifest.json"
      RMDir /r "$INSTDIR"
    ${endIf}
  ${endIf}
  CreateDirectory "$INSTDIR"
!macroend

!macro customInit
  !insertmacro ERP_PREPARE_REINSTALL
!macroend

# The pre-clean normally closed the app already; this covers an app started from
# a copy that is not registered, and still gives the user a retry.
!macro customCheckAppRunning
  !insertmacro ERP_CLOSE $INSTDIR $R0
  ${if} $R0 != 0
    ${if} ${Silent}
      SetErrorLevel 2
      Quit
    ${endIf}
    erpRetryClose:
      MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "$(appCannotBeClosed)" /SD IDCANCEL IDRETRY erpRetryTry
      SetErrorLevel 2
      Quit
    erpRetryTry:
      !insertmacro ERP_CLOSE $INSTDIR $R0
      ${if} $R0 != 0
        Goto erpRetryClose
      ${endIf}
  ${endIf}
  !insertmacro ERP_STOP_RUNTIME $INSTDIR
  Sleep 3000
!macroend

!macro customUnInstall
  ${ifNot} ${isUpdated}
    RMDir /r "$APPDATA\Business ERP Water POC"
    RMDir /r "$APPDATA\Business ERP Desktop"
    RMDir /r "$LOCALAPPDATA\Business ERP Water POC"
    RMDir /r "$LOCALAPPDATA\Business ERP Desktop"
  ${endIf}
!macroend
