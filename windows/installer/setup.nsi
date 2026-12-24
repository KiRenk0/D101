; 安装包脚本，由 scripts/pack.sh 调用。需要传入 VERSION、SOURCE、OUTPUT、FILES
Unicode true
SetCompressor /SOLID lzma
!include MUI2.nsh
!define NAME "D101"
; 注册表位置沿用更名前（AI跑团桌）的写法，旧版才能被识别并原地升级
!define REG "Software\Microsoft\Windows\CurrentVersion\Uninstall\AiCoc"
Name "${NAME}"
OutFile "${OUTPUT}"
RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Programs\D101"
InstallDirRegKey HKCU "Software\AiCoc" "InstallDir"
!define MUI_ICON "..\AiCoc.App\icon.ico"
!define MUI_UNICON "..\AiCoc.App\icon.ico"
!define MUI_DIRECTORYPAGE_TEXT_TOP "角色卡和存档会保存在安装位置下的 data 文件夹里。不想占用 C 盘，请在这里换到其他盘。"
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\D101.exe"
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"
VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "${NAME}"
VIAddVersionKey "FileDescription" "${NAME} 安装程序"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" ""

; 程序运行时文件被占用，先请用户关闭
!macro CheckClosed EXE
  !define ID ${__COUNTER__}
  retry_${ID}:
  IfFileExists "$INSTDIR\${EXE}" 0 closed_${ID}
  ClearErrors
  FileOpen $0 "$INSTDIR\${EXE}" a
  IfErrors 0 free_${ID}
  MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "${NAME} 正在运行，请先关闭它。" /SD IDCANCEL IDRETRY retry_${ID}
  Abort
  free_${ID}:
  FileClose $0
  closed_${ID}:
  !undef ID
!macroend

Section
  !insertmacro CheckClosed "D101.exe"
  ; 更名前的程序文件
  !insertmacro CheckClosed "AiCoc.exe"
  ; 升级时先按上一版的清单删掉旧程序文件，data 不动
  IfFileExists "$INSTDIR\uninstall.exe" 0 +2
  ExecWait '"$INSTDIR\uninstall.exe" /S _?=$INSTDIR'
  SetOutPath "$INSTDIR"
  File /r "${SOURCE}\*"
  WriteUninstaller "$INSTDIR\uninstall.exe"
  CreateShortcut "$SMPROGRAMS\${NAME}.lnk" "$INSTDIR\D101.exe"
  CreateShortcut "$DESKTOP\${NAME}.lnk" "$INSTDIR\D101.exe"
  WriteRegStr HKCU "Software\AiCoc" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "${REG}" "DisplayName" "${NAME}"
  WriteRegStr HKCU "${REG}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${REG}" "DisplayIcon" "$INSTDIR\D101.exe"
  WriteRegStr HKCU "${REG}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegStr HKCU "${REG}" "InstallLocation" "$INSTDIR"
  WriteRegDWORD HKCU "${REG}" "NoModify" 1
  WriteRegDWORD HKCU "${REG}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  !insertmacro CheckClosed "D101.exe"
  ; 只删安装时放进去的文件，不整个删除文件夹
  !include "${FILES}"
  Delete "$INSTDIR\uninstall.exe"
  Delete "$SMPROGRAMS\${NAME}.lnk"
  Delete "$DESKTOP\${NAME}.lnk"
  DeleteRegKey HKCU "${REG}"
  DeleteRegKey HKCU "Software\AiCoc"
  IfSilent done
  IfFileExists "$INSTDIR\data\*.*" 0 done
  MessageBox MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2 "要同时删除角色卡、模组和全部存档吗？删除后无法恢复。$\n$\n$INSTDIR\data" IDNO done
  RMDir /r "$INSTDIR\data"
  done:
  RMDir "$INSTDIR"
SectionEnd
