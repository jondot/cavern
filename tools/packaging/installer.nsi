; Windows installer: makensis -DVERSION=0.9.4 -DSRC=build/windows -DOUT=dist/Cavern-v0.9.4-windows-setup.exe tools/packaging/installer.nsi
; Installs for the current user only (no admin prompt) into %LOCALAPPDATA%\Programs\Cavern, with a
; Start menu entry, a desktop shortcut and an uninstaller in Apps & features. Saves and settings live in
; %APPDATA%\Godot\app_userdata\Cavern and are kept on uninstall.
Unicode true
!include "MUI2.nsh"

Name "Cavern"
OutFile "${OUT}"
InstallDir "$LOCALAPPDATA\Programs\Cavern"
InstallDirRegKey HKCU "Software\Cavern" "InstallDir"
RequestExecutionLevel user
SetCompressor /SOLID lzma
BrandingText "Cavern ${VERSION}"

VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "Cavern"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "FileDescription" "Cavern installer"
VIAddVersionKey "LegalCopyright" "Dotan J. Nahum"

!define MUI_ICON "..\..\branding\icon.ico"
!define MUI_UNICON "..\..\branding\icon.ico"
!define MUI_FINISHPAGE_RUN "$INSTDIR\Cavern.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Play Cavern now"
!define UNINST "Software\Microsoft\Windows\CurrentVersion\Uninstall\Cavern"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Section "Cavern"
  SetOutPath "$INSTDIR"
  File "${SRC}\Cavern.exe"
  File "${SRC}\cavern_net.dll"
  File "${SRC}\How to play.txt"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortcut "$SMPROGRAMS\Cavern.lnk" "$INSTDIR\Cavern.exe"
  CreateShortcut "$DESKTOP\Cavern.lnk" "$INSTDIR\Cavern.exe"
  WriteRegStr HKCU "Software\Cavern" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "${UNINST}" "DisplayName" "Cavern"
  WriteRegStr HKCU "${UNINST}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINST}" "Publisher" "Dotan J. Nahum"
  WriteRegStr HKCU "${UNINST}" "DisplayIcon" "$INSTDIR\Cavern.exe"
  WriteRegStr HKCU "${UNINST}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINST}" "URLInfoAbout" "https://github.com/jondot/cavern"
  WriteRegStr HKCU "${UNINST}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegDWORD HKCU "${UNINST}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINST}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  Delete "$INSTDIR\Cavern.exe"
  Delete "$INSTDIR\cavern_net.dll"
  Delete "$INSTDIR\How to play.txt"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\Cavern.lnk"
  Delete "$DESKTOP\Cavern.lnk"
  DeleteRegKey HKCU "${UNINST}"
  DeleteRegKey HKCU "Software\Cavern"
SectionEnd
