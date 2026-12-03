-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Copyright (C) 2026 Cruxbit Labs
-- pandoc filter for the docs site (site/build.sh):
--   links between docs (install.md#x) point at the built pages (install.html#x), README.md at index.html;
--   links out of docs/ (../skills/..., ../LICENSE) point at the file on GitHub;
--   ```mermaid blocks become <pre class="mermaid">, drawn in the browser by assets/mermaid.min.js;
--   the first heading is the page's title, and is left out of the body (the template prints it).
local repo = "https://github.com/cruxbitlabs/agent-bridge/blob/main/"

local function rewrite(url)
  if url:match("^%a[%w+.-]*:") or url:match("^#") or url:match("^//") then return url end
  local path, frag = url:match("^([^#]*)(.*)$")
  if path:match("^%.%./") then
    return repo .. path:gsub("^%.%./", "") .. frag
  end
  if path == "README.md" then return "index.html" .. frag end
  if path:match("%.md$") then return path:gsub("%.md$", ".html") .. frag end
  return url
end

function Link(el)
  el.target = rewrite(el.target)
  return el
end

function Image(el)
  el.src = rewrite(el.src)
  return el
end

function CodeBlock(el)
  if el.classes[1] == "mermaid" then
    local esc = el.text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
    return pandoc.RawBlock("html", '<figure class="diagram"><pre class="mermaid">' .. esc .. "</pre></figure>")
  end
end

-- wide tables scroll inside their own box instead of the page
function Table(el)
  return { pandoc.RawBlock("html", '<div class="table-wrap">'), el, pandoc.RawBlock("html", "</div>") }
end

function Pandoc(doc)
  local blocks = doc.blocks
  if blocks[1] and blocks[1].t == "Header" and blocks[1].level == 1 then
    doc.meta.title = pandoc.utils.stringify(blocks[1].content)
    blocks:remove(1)
  end
  -- the docs overview has only short lines: say what it is
  doc.meta.pagedesc = pandoc.RawInline("html", "Documentation for agent-bridge: install, pairing, jobs, messages and tasks, the monitor, every command and config key, security and troubleshooting.")
  -- the first paragraph, plain and cut at a word under 160 characters, is the page's description
  for _, b in ipairs(blocks) do
    local t = b.t == "Para" and pandoc.utils.stringify(b):gsub("%s+", " ") or ""
    if #t >= 50 then
      if #t > 158 then t = t:sub(1, 157):gsub("%s+%S*$", ""):gsub("[%.,;:]$", "") .. "…" end
      doc.meta.pagedesc = pandoc.RawInline("html", t:gsub("&", "&amp;"):gsub('"', "&quot;"):gsub("<", "&lt;"))
      break
    end
  end
  return doc
end
