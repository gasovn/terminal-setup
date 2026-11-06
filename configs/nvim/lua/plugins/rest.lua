-- Plain Lua rocks rest.nvim requires; their modules live at the repo root, not under lua/
local rocks = { "xml2lua", "lua-mimetypes" }

local function jump_request(flags)
  vim.fn.search("^###", flags)
end

return {
  -- HTTP client for .http files (IntelliJ/VS Code REST Client format).
  -- Rockspec dependencies are installed as regular plugins since lazy rocks are disabled.
  {
    "rest-nvim/rest.nvim",
    ft = "http",
    dependencies = {
      "nvim-neotest/nvim-nio",
      "j-hui/fidget.nvim",
      { "manoelcampos/xml2lua", lazy = true },
      { "lunarmodules/lua-mimetypes", lazy = true },
    },
    init = function()
      local root = require("lazy.core.config").options.root
      for _, name in ipairs(rocks) do
        package.path = ("%s/%s/?.lua;%s/%s/?/init.lua;"):format(root, name, root, name) .. package.path
      end
    end,
    keys = {
      { "<leader>hr", "<cmd>Rest run<cr>", desc = "Run HTTP Request", ft = "http" },
      { "<leader>hl", "<cmd>Rest last<cr>", desc = "Replay Last Request", ft = "http" },
      { "<leader>hi", "<cmd>Rest curl yank<cr>", desc = "Yank Request as curl", ft = "http" },
      { "[r", function() jump_request("bW") end, desc = "Prev Request", ft = "http" },
      { "]r", function() jump_request("W") end, desc = "Next Request", ft = "http" },
    },
  },
}
