!include LogicLib.nsh

# Run by customCheckAppRunning before setup replaces files. The running instance
# receives the flag through Electron's single-instance lock, stops its local
# runtime and exits; `start` returns at once so a stale copy cannot hang setup.
!macro ERP_REQUEST_QUIT _DIR
  ${if} ${FileExists} "${_DIR}\${APP_EXECUTABLE_FILENAME}"
    # Only poke an app that is actually running: launching it just to pass the
    # flag starts a fresh instance, which during an install races the file
    # replacement and flashes "Local service exited".
    !insertmacro ERP_APP_RUNNING $R3
    ${if} $R3 == 0
      nsExec::Exec `"$SYSDIR\cmd.exe" /S /C start "" "${_DIR}\${APP_EXECUTABLE_FILENAME}" --quit-for-install`
      Pop $0
    ${endIf}
  ${endIf}
!macroend

# Any install location counts: a previous per-user copy keeps the same process
# name, and electron-builder's own filter only looked at this install folder.
# Self-contained on purpose: this file is also compiled into the uninstaller,
# which does not carry electron-builder's FIND_PROCESS helpers.
!macro ERP_APP_RUNNING _RESULT
  nsExec::Exec `"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "$$n=[IO.Path]::GetFileNameWithoutExtension('${APP_EXECUTABLE_FILENAME}'); if (Get-Process -Name $$n -ErrorAction SilentlyContinue) { exit 0 } else { exit 1 }"`
  Pop ${_RESULT}
!macroend

# electron-builder's default asks the user to close Business ERP and then shows
# "cannot be closed / Retry" when the process survives, which is what a window
# close does here: the app keeps running for its tray and local database. Ask it
# to quit instead, wait for the runtime to stop, and force-close only if it does
# not. The retry prompt stays for a process that even that cannot close.
# The app keeps its PostgreSQL/Nest/Next runtime in separate, detached processes,
# so removing just the window process leaves the installed runtime files locked and
# the previous uninstaller waits on them. Stop anything running from this install's
# runtime folder once the app itself is gone.
!macro ERP_TRACE _MESSAGE
  FileOpen $R4 "$TEMP\business-erp-setup.log" a
  FileWrite $R4 "${_MESSAGE}$\r$\n"
  FileClose $R4
!macroend

!macro ERP_STOP_RUNTIME _DIR
  !insertmacro ERP_TRACE "stop-runtime dir=${_DIR}"
  # The installer is 32-bit, so $SYSDIR resolves to 32-bit PowerShell, which reports an
  # empty Path for 64-bit processes and would match nothing. Sysnative reaches the
  # 64-bit host so the path filter sees the real executable paths.
  nsExec::Exec `"$WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "Get-Process -ErrorAction SilentlyContinue | Where-Object { $$_.Path -and $$_.Path.StartsWith('${_DIR}\resources\runtime\','CurrentCultureIgnoreCase') } | Stop-Process -Force -ErrorAction SilentlyContinue"`
  Pop $0
  !insertmacro ERP_TRACE "stop-runtime powershell=$0"
!macroend

!macro customCheckAppRunning
  !insertmacro ERP_TRACE "check-app start"
  !insertmacro ERP_REQUEST_QUIT $INSTDIR

  StrCpy $R1 0
  erpCheckAppRunning:
    !insertmacro ERP_APP_RUNNING $R0
    ${if} $R0 != 0
      Goto erpAppClosed
    ${endIf}
    IntOp $R1 $R1 + 1
    ${if} $R1 == 30
      # An app from an older release does not know --quit-for-install, and the
      # local Postgres/Nest/Next runtime is its child, so close the whole tree:
      # killing only the window process would leave those files locked.
      DetailPrint "Force-closing ${PRODUCT_NAME}…"
      !insertmacro ERP_TRACE "force-close app tree"
      nsExec::Exec `"$SYSDIR\taskkill.exe" /F /T /IM "${APP_EXECUTABLE_FILENAME}"`
      Pop $0
    ${endIf}
    ${if} $R1 >= 36
      ${if} ${Silent}
        SetErrorLevel 2
        Quit
      ${endIf}
      MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "$(appCannotBeClosed)" /SD IDCANCEL IDRETRY erpRetryClose
      SetErrorLevel 2
      Quit
    ${endIf}
    Sleep 500
    Goto erpCheckAppRunning

  erpRetryClose:
    !insertmacro ERP_REQUEST_QUIT $INSTDIR
    StrCpy $R1 0
    Goto erpCheckAppRunning

  erpAppClosed:
    !insertmacro ERP_TRACE "app closed after $R1 polls"
    !insertmacro ERP_STOP_RUNTIME $INSTDIR
    Sleep 3000
!macroend

# Setup replaces an older release in place. electron-builder hands that job to the
# installed uninstaller with an --updated flag, and the 0.4.29 uninstaller aborts
# its move-aside step and returns 2 (five retries, then setup quits with 2 and
# installs nothing). Prepare the registered install here instead: close its app,
# stop its runtime, delete its files and uninstall registration, and let setup
# install cleanly. The local business data in %APPDATA% is not touched.
#
# The folder comes from the uninstall registration, not from $INSTDIR: the wizard
# lets the user choose a different target folder, and the old install must still
# be cleaned up. $R2 receives the registered folder (empty when nothing is
# registered).
!macro ERP_FIND_REGISTERED_INSTALL
  StrCpy $R2 ""
  Delete "$TEMP\business-erp-old-install.txt"
  nsExec::Exec `"$WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "$$out=Join-Path $$env:TEMP 'business-erp-old-install.txt'; $$dirs=@(); Get-ChildItem 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall','HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue | ForEach-Object { $$u=$$_.GetValue('UninstallString'); if ($$u -and ($$u -like '*Uninstall Business ERP Desktop.exe*')) { $$exe=[string]$$u; if ($$exe.StartsWith([char]34)) { $$exe=$$exe.Substring(1); $$i=$$exe.IndexOf([char]34); if ($$i -gt 0) { $$exe=$$exe.Substring(0,$$i) } } else { $$exe=($$exe -split ' ')[0] }; $$d=Split-Path -Parent $$exe; if ($$d -and (Test-Path (Join-Path $$d 'Uninstall Business ERP Desktop.exe'))) { $$dirs+=$$d }; Remove-Item $$_.PSPath -Recurse -Force -ErrorAction SilentlyContinue } }; [IO.File]::WriteAllText($$out, ($$dirs | Select-Object -First 1))"`
  Pop $0
  ${if} ${FileExists} "$TEMP\business-erp-old-install.txt"
    FileOpen $R4 "$TEMP\business-erp-old-install.txt" r
    FileRead $R4 $R2
    FileClose $R4
    Delete "$TEMP\business-erp-old-install.txt"
  ${endIf}
!macroend

!macro ERP_PREPARE_REINSTALL
  !insertmacro ERP_FIND_REGISTERED_INSTALL
  ${if} $R2 == ""
    StrCpy $R2 "$INSTDIR"
  ${endIf}
  ${if} ${FileExists} "$R2\Uninstall Business ERP Desktop.exe"
    !insertmacro ERP_TRACE "prepare-reinstall old=$R2 target=$INSTDIR"
    !insertmacro ERP_REQUEST_QUIT $R2
    StrCpy $R1 0
    erpPrepareWait:
      IntOp $R1 $R1 + 1
      !insertmacro ERP_APP_RUNNING $R0
      ${if} $R0 != 0
        Goto erpPrepareClosed
      ${endIf}
      ${if} $R1 == 30
        nsExec::Exec `"$SYSDIR\taskkill.exe" /F /T /IM "${APP_EXECUTABLE_FILENAME}"`
        Pop $0
      ${endIf}
      ${if} $R1 >= 34
        Goto erpPrepareClosed
      ${endIf}
      Sleep 500
      Goto erpPrepareWait
    erpPrepareClosed:
      !insertmacro ERP_STOP_RUNTIME $R2
      Sleep 2000
      # The installer's working directory is $INSTDIR (set in .onInit); leave it
      # before the folders are removed and recreate the target for the file copy.
      SetOutPath "$TEMP"
      RMDir /r "$R2"
      ${if} $R2 != "$INSTDIR"
        RMDir /r "$INSTDIR"
      ${endIf}
      CreateDirectory "$INSTDIR"
      !insertmacro ERP_TRACE "prepare-reinstall done old exists=$R2"
  ${endIf}
  ${if} ${FileExists} "$TEMP\business-erp-old-install.txt"
    Delete "$TEMP\business-erp-old-install.txt"
  ${endIf}
!macroend

!macro customInit
  !insertmacro ERP_PREPARE_REINSTALL
!macroend

!macro customUnInstall
  ${ifNot} ${isUpdated}
    RMDir /r "$APPDATA\Business ERP Water POC"
    RMDir /r "$APPDATA\Business ERP Desktop"
    RMDir /r "$LOCALAPPDATA\Business ERP Water POC"
    RMDir /r "$LOCALAPPDATA\Business ERP Desktop"
  ${endIf}
!macroend
