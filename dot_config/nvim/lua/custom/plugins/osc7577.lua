-- Program Resume (OSC 7577): after a Rex restart, each nvim comes back with
-- its windows, tabs and buffers. Must load at startup to report and save the
-- session; a no-op outside a terminal that sets OSC7577_TOKEN.
-- Rex only runs the resume command because of the trust rule in rex/init.lua.
return { "jeffrom/nvim-osc7577", lazy = false }
