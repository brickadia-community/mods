# Unpack a mod

## In the game

Find the mod in the mods list, and click its **Make an editable copy** button.

## In your browser

Drop a packed mod (`.brz`) here to see what's in it and download it as a `.zip`. The page reads
the file in your browser with [brs-js](https://www.npmjs.com/package/brs-js), loaded from npm
through the jsDelivr CDN; your file is never uploaded.

<div id="brz-unpack">
  <div class="brz-drop" role="button" tabindex="0">
    Drop a <code>.brz</code> file here, or click to choose one.
    <input type="file" accept=".brz" hidden>
  </div>
  <p class="brz-status" role="status"></p>
  <div class="brz-result" hidden>
    <div class="brz-card" hidden>
      <img class="brz-icon" alt="">
      <div>
        <p class="brz-name"></p>
        <p class="brz-meta"></p>
        <p class="brz-authors"></p>
        <p class="brz-description"></p>
        <p class="brz-deps"></p>
      </div>
    </div>
    <img class="brz-screenshot" alt="" hidden>
    <p class="brz-title"></p>
    <p><a class="brz-download" href="#">Download</a></p>
    <table>
      <thead><tr><th>File</th><th>Size</th></tr></thead>
      <tbody></tbody>
    </table>
    <div class="brz-preview" hidden>
      <p><strong class="brz-preview-name"></strong></p>
      <pre><code class="brz-preview-text"></code></pre>
    </div>
  </div>
</div>

<script type="module" src="assets/unpack.js"></script>

Click a script or `bundle.json` in the list to read it here. A mod from someone else is their
code: read it before you put it in `Saved/Mods`.

The zip holds one folder named after the file, so unzipping it into `Saved/Mods` gives you a
loose copy of the mod. The page refuses a `.brz` with a path that would land outside that
folder, a name Windows can't store, or two names that differ only in case.

## From a terminal

Use the game's own [`brpack`](tools.md#pack-and-unpack-with-the-games-tool-brpack), which is next to
the game's executable:

```sh
brpack unpack my_mod.brz -o my_mod
```

It's Windows only. On another system, use
[`tools/brz.mjs`](tools.md#unpack-without-the-game-brzmjs).
