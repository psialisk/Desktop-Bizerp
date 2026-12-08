!include LogicLib.nsh

# Run by customCheckAppRunning before setup replaces files. The running instance
# receives the flag through Electron's single-instance lock, stops its local
# runtime and exits; `start` returns at once so a stale copy cannot hang setup.
!macro ERP_REQUEST_QUIT
  ${if} ${FileExists} "$INSTDIR\${APP_EXECUTABLE_FILENAME}"
    nsExec::Exec `"$SYSDIR\cmd.exe" /S /C start "" "$INSTDIR\${APP_EXECUTABLE_FILENAME}" --quit-for-install`
    Pop $0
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
!macro customCheckAppRunning
  !insertmacro ERP_REQUEST_QUIT

  StrCpy $R1 0
  erpCheckAppRunning:
    !insertmacro ERP_APP_RUNNING $R0
    ${if} $R0 != 0
      Goto erpAppClosed
    ${endIf}
    IntOp $R1 $R1 + 1
    ${if} $R1 == 30
      DetailPrint "Force-closing ${PRODUCT_NAME}…"
      nsExec::Exec `"$SYSDIR\taskkill.exe" /F /IM "${APP_EXECUTABLE_FILENAME}"`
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
    !insertmacro ERP_REQUEST_QUIT
    StrCpy $R1 0
    Goto erpCheckAppRunning

  erpAppClosed:
!macroend

!macro customUnInstall
  ${ifNot} ${isUpdated}
    RMDir /r "$APPDATA\Business ERP Water POC"
    RMDir /r "$APPDATA\Business ERP Desktop"
    RMDir /r "$LOCALAPPDATA\Business ERP Water POC"
    RMDir /r "$LOCALAPPDATA\Business ERP Desktop"
  ${endIf}
!macroend
