; TAK Easy Server installer hooks (Tauri NSIS).

!macro NSIS_HOOK_PREUNINSTALL
  ; Silent uninstalls (such as during an update) keep the server.
  MessageBox MB_YESNO|MB_ICONQUESTION "Also remove the TAK server and all of its data?$\r$\n$\r$\nThis deletes users, devices, maps and certificates. Choose No to keep the server so a later install can use it again." /SD IDNO IDNO tes_keep_server
    DetailPrint "Removing the TAK server..."
    nsExec::ExecToLog 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$INSTDIR\engine\tes.ps1" uninstall -Yes'
  tes_keep_server:
!macroend
