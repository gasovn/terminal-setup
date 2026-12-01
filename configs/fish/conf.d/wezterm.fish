# WezTerm shell integration for Fish

# Delete key — forward delete (WezTerm sends ctrl-h instead of proper delete with kitty keyboard)
bind ctrl-h delete-char
bind \e\[3~ delete-char
bind \e\[3\;5~ kill-word

# Set tab title to current command while running, and hand the command to the
# session restore. A command typed with a leading space stays out of history,
# and out of the session too.
function __wezterm_preexec --on-event fish_preexec
    printf '\e]0;%s\e\\' (string sub -l 60 -- $argv)
    string match -q -- ' *' "$argv"; and return
    printf '\e]1337;SetUserVar=wezterm_last_cmd=%s\a' (printf '%s\t%s' (date +%s%3N) "$argv" | base64 -w0)
end

# Session restore passes the pane's last command in WEZTERM_RESTORE_CMD; it goes
# into the prompt unexecuted, once.
function __wezterm_restore_cmd --on-event fish_prompt
    functions -e __wezterm_restore_cmd
    set -q WEZTERM_RESTORE_CMD; or return
    commandline -r -- $WEZTERM_RESTORE_CMD
    set -e WEZTERM_RESTORE_CMD
end

# Reset tab title to directory after command
function __wezterm_postexec_title --on-event fish_postexec
    printf '\e]0;%s\e\\' (prompt_pwd)
end
