# Nexus website

The public site at **https://roost-framework.github.io/Nexus/**. Plain HTML
and CSS with a small progressive-enhancement script; no build step.

Preview locally:

```sh
python3 -m http.server --directory website 8000
```

Check before pushing:

```sh
node --check website/script.js
python3 website/check.py
```

Pushing changes under `website/` to `main` deploys the site through
`.github/workflows/pages.yml`.

- The look follows the Roost site (`roost-framework/swift-roost`, `website/`).
  Shared tokens and components (`style.css`, `script.js`, `assets/theme.js`)
  are copied by hand from `swift-roost/website/`, not linked; keep them in step.
- Keep version numbers in the hero badge, install command and code samples
  aligned with releases.
- Code samples must compile against the latest release: paste them into a
  scratch file in a test target, run `swift build --build-tests`, then delete it.
