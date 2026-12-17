# Emulation: media features, viewport, network

## Media features (`emulate`)

```bash
safari t5 emulate dark                      # prefers-color-scheme: dark
safari t5 emulate light reduced-motion      # several at once
safari t5 emulate print                     # print styles on screen (screen rules stop)
safari t5 emulate off                       # the page's own media again
```

- Values: `dark`/`light`, `reduced-motion`/`motion` (no-preference), `print`/`screen`. One `emulate` replaces the last; `off` stands alone.
- The result counts the stylesheets rewritten and the cross-origin ones left as they are (their rules cannot be read; a CDN stylesheet keeps the system's scheme). `matchMedia` follows too.
- It lasts for the tab: reloads, and other sites the tab goes to (sent again after the command that took it there, so a script that read `matchMedia` while that page loaded saw the real value). Leaving a document clears its override. The daemon reapplies active settings after navigation.
- Not changed: built-in colours of form controls and scrollbars (`color-scheme`), `<picture><source media>`, and media listeners the page added before `emulate`.
- Check the effect with `shot`, or `js 'getComputedStyle(document.body).backgroundColor'`.

## Network (`network`)

```bash
safari t5 network offline     # the page's fetch/XHR fail; navigator.onLine is false
safari t5 network online
safari t5 network slow 800    # fetch/XHR wait 800 ms before they go (logs show "(slowed)")
safari t5 network fast
```

- Only the page's own fetch and XHR: images, scripts, page loads and WebSockets still work. Blocking those needs `route --global`, which hits every Safari tab (`network-mocking.md`).
- They are routes: `route --list` shows them, `unroute` removes them with the rest, while `unroute '*'` removes only a user wildcard route; your own `route` mocks still answer while offline if you add them afterwards.
- Like `emulate`, they last for the tab across loads, renewed while safari runs.
