set legacy_daemon to "/Library/LaunchDaemons/" & "com.carriez." & "RustDesk_service.plist"
set legacy_agent to "/Library/LaunchAgents/" & "com.carriez." & "RustDesk_server.plist"
set sh1 to "launchctl bootout system/com.carriez.RustDesk_service 2>/dev/null || launchctl unload -w /Library/LaunchDaemons/com.carriez.RustDesk_service.plist 2>/dev/null || true; launchctl bootout system/" & "com.carriez." & "RustDesk_service 2>/dev/null || launchctl unload -w " & quoted form of legacy_daemon & " 2>/dev/null || true;"
set sh2 to "/bin/rm -f /Library/LaunchDaemons/com.carriez.RustDesk_service.plist " & quoted form of legacy_daemon & ";"
set sh3 to "/bin/rm -f /Library/LaunchAgents/com.carriez.RustDesk_server.plist " & quoted form of legacy_agent & ";"

set sh to sh1 & sh2 & sh3
do shell script sh with prompt "RustDesk wants to remove its background service" with administrator privileges