on run {daemon_file, agent_file, user}

  set prefs_dir to "/Users/" & user & "/Library/Preferences/com.carriez.RustDesk/"
  set prefs_toml to quoted form of (prefs_dir & "RustDesk.toml")
  set prefs2_toml to quoted form of (prefs_dir & "RustDesk2.toml")

  set legacy_daemon to "/Library/LaunchDaemons/" & "com.carriez." & "RustDesk_service.plist"
  set legacy_agent to "/Library/LaunchAgents/" & "com.carriez." & "RustDesk_server.plist"
  set legacy_agent_label to "com.carriez." & "RustDesk_server"
  set sh0 to "uid=$(id -u " & quoted form of user & " 2>/dev/null || true); if [ -n \"$uid\" ]; then launchctl bootout gui/$uid/" & quoted form of legacy_agent_label & " 2>/dev/null || launchctl bootout user/$uid/" & quoted form of legacy_agent_label & " 2>/dev/null || launchctl unload -w " & quoted form of legacy_agent & " 2>/dev/null || true; else launchctl unload -w " & quoted form of legacy_agent & " 2>/dev/null || true; fi; launchctl bootout system/" & "com.carriez." & "RustDesk_service 2>/dev/null || launchctl unload -w " & quoted form of legacy_daemon & " 2>/dev/null || true; rm -f " & quoted form of legacy_daemon & " " & quoted form of legacy_agent & " 2>/dev/null || true;"

  set sh1 to "echo " & quoted form of daemon_file & " > /Library/LaunchDaemons/com.carriez.RustDesk_service.plist && chown root:wheel /Library/LaunchDaemons/com.carriez.RustDesk_service.plist;"

  set sh2 to "echo " & quoted form of agent_file & " > /Library/LaunchAgents/com.carriez.RustDesk_server.plist && chown root:wheel /Library/LaunchAgents/com.carriez.RustDesk_server.plist;"

  set sh3 to "mkdir -p /var/root/Library/Preferences/com.carriez.RustDesk/ && cp -rf " & prefs_toml & " /var/root/Library/Preferences/com.carriez.RustDesk/ 2>/dev/null || true;"

  set sh4 to "cp -rf " & prefs2_toml & " /var/root/Library/Preferences/com.carriez.RustDesk/ 2>/dev/null || true;"

  set sh5 to "launchctl bootout system/com.carriez.RustDesk_service 2>/dev/null || launchctl unload -w /Library/LaunchDaemons/com.carriez.RustDesk_service.plist 2>/dev/null || true; launchctl bootstrap system /Library/LaunchDaemons/com.carriez.RustDesk_service.plist 2>/dev/null || launchctl load -w /Library/LaunchDaemons/com.carriez.RustDesk_service.plist;"

  set sh to sh0 & sh1 & sh2 & sh3 & sh4 & sh5

  do shell script sh with prompt "RustDesk wants to install its background service" with administrator privileges
end run
