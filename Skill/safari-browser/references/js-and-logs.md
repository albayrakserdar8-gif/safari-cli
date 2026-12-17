# JavaScript and logs

## `js`

```bash
safari t5 js 'document.title'                       # a bare expression is returned
safari t5 js 'const n = document.links.length; return n * 2'
safari t5 js 'el.getAttribute("datetime")' e12      # an element after the code is `el`
safari t5 js - <<'EOF'
const rows = [...document.querySelectorAll('tr')];
return rows.map(r => r.innerText).join('\n');
EOF
```

- Several statements need `return`. Strings print as plain text, other values as JSON. Async code is fine; 15 s limit.
- It runs in the top frame only; frame content: `read`/`text`.
- Use it for data `read` and `text` do not show. Do not click or type with it when `click`/`fill` can.
- `(page CSP blocks eval: …)` on stderr is normal on strict sites (GitHub, Hacker News): the code ran and the result is right; it only could not see the page's own JavaScript variables (`window.app…`). DOM reads work.
- Output is capped at 4000 chars: `--max 0` or `-o FILE` for more.

## `logs`

```bash
safari t5 logs                 # console
safari t5 logs --errors        # or --warn
safari t5 logs --new           # only lines since your last logs call
safari t5 logs --net           # requests, with ids like n4
safari t5 logs --net -p '\.jpg'   # case-insensitive regex, substring if invalid. Use -p to include static assets.
safari t5 logs --id n4         # one request: headers both ways, request body, response body
safari t5 logs --clear
```

- `ERR` means no response was seen (aborted, blocked or served from cache), not always a failure: an image can be `ERR` and still show. Check a suspect image with `js 'el.naturalWidth' e5` (0 = broken).
- In tabs from `open` (and popups they open), console capture starts as each page commits; very early inline output can still be missed, and the note says how many ms in it started. In other tabs it starts at safari's first command, then with each later same-site load. For earlier lines: `go reload`, then `logs`. Request capture starts when the page opens (pages from before the extension need a reload).
- After an action, `· failed: n7 POST 400 …` already names failed requests; `logs --id n7` shows the body.
- Bodies: first 4000 chars (request bodies 1000); streamed responses keep none. Credential headers (Authorization, Cookie, tokens) show as `(hidden)`. Console objects are a short preview.
