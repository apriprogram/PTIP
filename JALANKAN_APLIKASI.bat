@echo off
cd /d "%~dp0"
echo Memeriksa server SIPP Sync...
netstat -ano | findstr /C:"127.0.0.1:5300 " | findstr "LISTENING" >nul
if errorlevel 1 (
  echo Memulai server di localhost:5300...
  start "SIPP Sync Server" powershell -NoExit -NoProfile -ExecutionPolicy Bypass -File "%~dp0server.ps1"
  timeout /t 3 /nobreak >nul
) else (
  echo Server sudah berjalan.
)
echo Membuka aplikasi...
start chrome.exe --app="http://localhost:5300/" --user-data-dir="%TEMP%\SippSyncApp" --disable-features=SameSiteByDefaultCookies,CookiesWithoutSameSiteMustBeSecure,TrackingProtection3pcd --disable-web-security --test-type
if errorlevel 1 (
  start msedge.exe --app="http://localhost:5300/" --user-data-dir="%TEMP%\SippSyncAppEdge" --disable-features=SameSiteByDefaultCookies,CookiesWithoutSameSiteMustBeSecure,TrackingProtection3pcd --disable-web-security --test-type
  if errorlevel 1 (
    start "" "http://localhost:5300/"
  )
)