; Установщик «Мусорщик». Ставится в профиль пользователя, права администратора не нужны.
; Тихо: Musorshchik-Setup.exe /S [/RESTART] [/D=папка]   (/RESTART — открыть программу после установки, так делает кнопка обновления)
Unicode true
SetCompressor /SOLID lzma
SetCompressorDictSize 32

!define APPNAME   "Мусорщик"
!define APPID     "Musorshchik"
!define EXE       "Musorshchik.exe"
!ifndef VERSION
  !define VERSION "0.0.0"
!endif
!define UNINSTKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APPID}"

Name "${APPNAME}"
OutFile "..\dist\Musorshchik-Setup.exe"
RequestExecutionLevel user
BrandingText "${APPNAME} ${VERSION}"
ShowInstDetails nevershow
ShowUninstDetails nevershow

VIProductVersion "${VERSION}.0"
VIAddVersionKey /LANG=1049 "ProductName" "${APPNAME}"
VIAddVersionKey /LANG=1049 "FileDescription" "Установка программы «${APPNAME}»"
VIAddVersionKey /LANG=1049 "FileVersion" "${VERSION}"
VIAddVersionKey /LANG=1049 "ProductVersion" "${VERSION}"
VIAddVersionKey /LANG=1049 "LegalCopyright" "St_Max, лицензия MIT"

!include "MUI2.nsh"
!include "FileFunc.nsh"
!include "LogicLib.nsh"

!define MUI_ICON "..\scanner.ico"
!define MUI_UNICON "..\scanner.ico"
!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TITLE "Установка ${APPNAME} ${VERSION}"
!define MUI_WELCOMEPAGE_TEXT "Программа показывает, что занимает место на диске и что выросло с прошлого раза, находит одинаковые и ненужные файлы, удаляет программы вместе с остатками.$\r$\n$\r$\nПрава администратора для установки не нужны. Если Мусорщик открыт, закройте его."
!insertmacro MUI_PAGE_WELCOME
!define MUI_COMPONENTSPAGE_NODESC
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\${EXE}"
!define MUI_FINISHPAGE_RUN_TEXT "Открыть Мусорщик"
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "Russian"

; ---------- ждём, пока программа закроется ----------
; Работающий exe нельзя открыть на запись. Сами процесс не завершаем: в нём может идти удаление.
!macro WaitClosed UN
Function ${UN}WaitClosed
  StrCpy $1 0
  again:
    IfFileExists "$INSTDIR\bin\rubyw.exe" 0 free
    ClearErrors
    FileOpen $0 "$INSTDIR\bin\rubyw.exe" a
    IfErrors busy
    FileClose $0
    ClearErrors
    FileOpen $0 "$INSTDIR\${EXE}" a
    IfErrors busy
    FileClose $0
    Goto free
  busy:
    IntOp $1 $1 + 1
    ${If} $1 < 40
      Sleep 500
      Goto again
    ${EndIf}
    IfSilent 0 +3
      SetErrorLevel 3
      Quit
    MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "Мусорщик открыт. Закройте его и нажмите «Повтор»." IDRETRY retry
    Quit
  retry:
    StrCpy $1 0
    Goto again
  free:
FunctionEnd
!macroend
!insertmacro WaitClosed ""
!insertmacro WaitClosed "un."

; Убрать файлы программы: только то, что поставили сами, на случай если папку выбрали общую
!macro RemoveApp
  RMDir /r "$INSTDIR\bin"
  RMDir /r "$INSTDIR\lib"
  RMDir /r "$INSTDIR\licenses"
  RMDir /r "$INSTDIR\src"
  Delete "$INSTDIR\no_bundler_setup.rb"
  Delete "$INSTDIR\LICENSE"
  Delete "$INSTDIR\THIRD-PARTY.md"
  Delete "$INSTDIR\${EXE}"
!macroend

Section "${APPNAME} (обязательно)"
  SectionIn RO
  Call WaitClosed
  ; чужая папка с такими же именами внутри — не трогаем
  ${If} ${FileExists} "$INSTDIR\*.*"
  ${AndIfNot} ${FileExists} "$INSTDIR\${EXE}"
    ${If} ${FileExists} "$INSTDIR\bin\*.*"
    ${OrIf} ${FileExists} "$INSTDIR\lib\*.*"
    ${OrIf} ${FileExists} "$INSTDIR\src\*.*"
      MessageBox MB_OK|MB_ICONSTOP "В папке $INSTDIR уже лежит что-то другое. Выберите пустую папку." /SD IDOK
      SetErrorLevel 4
      Quit
    ${EndIf}
  ${EndIf}
  !insertmacro RemoveApp
  SetOutPath "$INSTDIR"
  ClearErrors
  File /r "..\build\app\*.*"
  IfErrors 0 +4
    MessageBox MB_OK|MB_ICONSTOP "Не удалось записать файлы программы в $INSTDIR." /SD IDOK
    SetErrorLevel 5
    Quit
  WriteUninstaller "$INSTDIR\Uninstall.exe"

  CreateShortcut "$SMPROGRAMS\${APPNAME}.lnk" "$INSTDIR\${EXE}" "" "$INSTDIR\${EXE}" 0
  WriteRegStr HKCU "Software\${APPID}" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTKEY}" "DisplayName" "${APPNAME}"
  WriteRegStr HKCU "${UNINSTKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINSTKEY}" "DisplayIcon" "$INSTDIR\${EXE}"
  WriteRegStr HKCU "${UNINSTKEY}" "Publisher" "St_Max"
  WriteRegStr HKCU "${UNINSTKEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTKEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKCU "${UNINSTKEY}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
  WriteRegDWORD HKCU "${UNINSTKEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTKEY}" "NoRepair" 1
  ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
  WriteRegDWORD HKCU "${UNINSTKEY}" "EstimatedSize" $0
SectionEnd

Section "Ярлык на рабочем столе" SecDesk
  SetOutPath "$INSTDIR"
  CreateShortcut "$DESKTOP\${APPNAME}.lnk" "$INSTDIR\${EXE}" "" "$INSTDIR\${EXE}" 0
SectionEnd

Function .onInit
  ; папка: из /D, иначе прежняя, иначе в профиле
  ${If} $INSTDIR == ""
    ReadRegStr $INSTDIR HKCU "Software\${APPID}" "InstallDir"
  ${EndIf}
  ${If} $INSTDIR == ""
    StrCpy $INSTDIR "$LOCALAPPDATA\Programs\${APPID}"
  ${EndIf}
  ; при обновлении не возвращаем ярлык, который пользователь убрал
  ReadRegStr $0 HKCU "Software\${APPID}" "InstallDir"
  ${If} $0 != ""
  ${AndIfNot} ${FileExists} "$DESKTOP\${APPNAME}.lnk"
    !insertmacro UnselectSection ${SecDesk}
  ${EndIf}
FunctionEnd

Function .onInstSuccess
  IfSilent 0 done
  ${GetParameters} $0
  ClearErrors
  ${GetOptions} $0 "/RESTART" $1
  IfErrors done
  SetOutPath "$INSTDIR"
  Exec '"$INSTDIR\${EXE}"'
  done:
FunctionEnd

Section "Uninstall"
  Call un.WaitClosed
  !insertmacro RemoveApp
  Delete "$INSTDIR\Uninstall.exe"
  SetOutPath "$TEMP"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\${APPNAME}.lnk"
  Delete "$DESKTOP\${APPNAME}.lnk"
  DeleteRegKey HKCU "${UNINSTKEY}"
  DeleteRegKey HKCU "Software\${APPID}"
  ; настройки и запомненные размеры папок
  IfSilent keep
  MessageBox MB_YESNO|MB_ICONQUESTION "Удалить также настройки и запомненные размеры папок?" IDNO keep
    RMDir /r "$APPDATA\${APPID}"
    RMDir /r "$LOCALAPPDATA\${APPID}"
  keep:
SectionEnd