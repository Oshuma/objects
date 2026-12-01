# Object Explorer

Search for any object and break it down, level by level, from the whole thing to its parts, materials, molecules, atoms, nuclei and, finally, quarks.

![An ink pen, assembled, with the ink refill selected](docs/screenshots/02-object.png)

Object Explorer is a [Godot 4.7](https://godotengine.org) desktop app. Claude works out what an object is made of, down to chemical substances, and builds a 3D layout of the parts. The app works out everything below that from physics: molecular structures, crystal lattices, electron shells, nuclei and the quarks inside protons and neutrons.

## Tour

Search for an object, then double-click any component to break it down.

| | |
|---|---|
| ![Exploded view of the pen](docs/screenshots/03-exploded.png) | ![The writing tip: a tungsten-carbide ball in a brass socket](docs/screenshots/04-assembly.png) |
| **Exploded view** pulls an assembly apart so you can see what's inside. | **Assemblies and parts** are modelled at real dimensions, down to the 1 mm ball in a ballpoint tip. |
| ![The cap's materials, side by side](docs/screenshots/05-materials.png) | ![Copper as a crystal lattice](docs/screenshots/06-crystal.png) |
| **Materials** appear as samples sized by their share of the mass. | **Substances** become molecules or, for metals, a small crystal lattice. |
| ![A copper atom with its electron shells](docs/screenshots/07-atom.png) | ![A copper-63 nucleus: 29 protons and 34 neutrons](docs/screenshots/08-nucleus.png) |
| **Atoms** show the nucleus and electron shells, with real scales in the status bar. | **Nuclei** follow the liquid-drop model: protons and neutrons mixed throughout a sphere of radius 1.2·A^⅓ fm. |
| ![The three quarks in a proton](docs/screenshots/09-quarks.png) | |
| **Protons and neutrons** split into their valence quarks and gluon flux tubes: the bottom of the Standard Model. | |

The breadcrumb bar shows where you are, for example *ink pen › Ink refill › Writing tip › Socket › Free-cutting brass › Copper › Copper atom*. Click any step to jump back to it.

## Getting started

1. Install [Godot 4.7](https://godotengine.org/download) and make sure `godot` is on your `PATH`.
2. Run the app:

   ```sh
   make run        # or: godot --path .
   ```

3. When asked, enter an [Anthropic API key](https://console.anthropic.com/). The `ANTHROPIC_API_KEY` environment variable works too.

No key? Search for **ink pen**. It's an offline demo that goes all the way down to quarks without any API calls.

![The start screen](docs/screenshots/01-welcome.png)

## Using it

| Mouse (in the 3D view) | |
|---|---|
| Left-drag | Orbit |
| Right- or middle-drag | Pan |
| Wheel | Zoom |
| Click | Select a component |
| Double-click | Break it down |

| Keyboard | |
|---|---|
| Enter | Break down the selection |
| Backspace | Up one level |
| Alt+Home | Back to the whole object |
| Esc | Clear the selection |
| F | Reset the camera |
| Ctrl+L | New search |
| Ctrl+E | Exploded view |
| Ctrl+B | Show or hide labels |
| Ctrl+M | Animation on or off |
| F11 | Full screen |

The side panel shows the selected component's kind, size, mass share and formula. Open **Show Info** to load a short description of the component. Descriptions are fetched only when you ask for them, then cached.

## How it works

- **Objects to substances.** Each level is one request to Claude, using structured outputs for the components and their geometry. Responses are streamed, so you can watch the components arrive.
- **Background refinement.** A new layout appears immediately. The app then renders it from four views and sends those images back to Claude for corrections. When the corrections arrive, the layout updates in place.
- **Preloading.** While you look around, sub-assemblies are decomposed in the background, so they open instantly from the cache.
- **Substances and below.** Molecular structures, lattices, electron configurations, isotopes and nucleon makeup are computed locally from the formula. These levels need no API calls.

### Settings

Open **File ▸ Settings** to change:

| Setting | Default | Notes |
|---|---|---|
| Objects & parts model / effort | Claude Opus 5.5, medium | Higher effort can give better layouts, but responses are slower. |
| Materials model / effort | Claude Haiku 5.5, medium | Also used for Show Info descriptions, at low effort. |
| Geometry engine | Shape descriptions | See below. |
| Review each new layout | On | The background render-and-correct pass. |
| Preload sub-assemblies | On | Faster to explore, but uses more tokens. |
| Cache responses on disk | On | Clear the cache from the same dialog. |

### Geometry engines

- **Shape descriptions** (default). Claude describes each part using built-in primitives: lathe profiles, extrusions, lofts, sweeps, helices, rounded boxes, plus added or cut features and patterns.
- **Geometry script (built-in).** Claude writes each part in a small scripting language that the app interprets.
- **CadQuery service.** Claude writes real [CadQuery](https://cadquery.readthedocs.io) code, and a local service in `cad_service/` turns it into meshes. Start it with `docker compose up -d`. It listens only on `127.0.0.1:8765` and runs each script in a sandboxed container with a read-only filesystem, no capabilities, and CPU, memory and time limits.

### Data

Settings, cached responses and CAD meshes are stored in Godot's user data folder. On Linux that's `~/.local/share/godot/app_userdata/Object Explorer/`. `make clean` removes the cache and settings.

## Project layout

```
main.tscn, scripts/main.gd   UI, navigation and the 3D view
scripts/llm_client.gd        Claude requests: decompose, review, describe (streamed)
scripts/decomposer.gd        Builds the tree; background review and preloading
scripts/shapes.gd            Shape descriptions to meshes
scripts/geo_script.gd        The built-in geometry script language
scripts/cad_client.gd        Client for the CadQuery service
scripts/chemistry.gd         Formulas, structures, elements and electron shells
scripts/sample_catalog.gd    The offline "ink pen" demo
scripts/snapshot.gd          Off-screen renders for the layout review
scripts/validate.gd          Automatic layout checks
cad_service/                 CadQuery render service (FastAPI + Docker)
```
