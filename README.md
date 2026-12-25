# Conduit Docker

Docker containers in the [Omarchy](https://omarchy.org) bar, in the Conduit Dot design.

<p align="center"><img src="docs/list.png" alt="The Docker popup: two containers that need attention first, then two Compose projects, each on its own surface, with a switch on every row" width="380"></p>

## Features
- The bar shows how many containers are running. An exclamation-mark icon and a second count mean some are unhealthy or restarting.
- The popup puts containers that need attention first (unhealthy, restarting, or exited with an error), then Compose projects and lone containers. Everything stopped folds into one row.
- One switch starts or stops a container, or a whole project (through `docker compose -p`).
- Per container: logs in a terminal, restart, and copy of its published address.
- Stopping a project, or anything with `prod` in its name, asks twice. Change the word in the widget settings.
- Keys: Up, Down, Left, Right (fold), Enter (switch), `o` logs, `t` restart, `c` copy, `r` refresh.
- English and Indonesian.

## Requirements
Omarchy 4, and Docker usable without `sudo` (your user in the `docker` group).

## Install
```
omarchy plugin add https://github.com/andriar/omarchy-conduit-docker
omarchy bar put io.github.andriar.conduit-docker
```
Or, with the rest of the family: `./conduit install docker` in [omarchy-conduit](https://github.com/andriar/omarchy-conduit).

## Using it
Left click opens the list, right click refreshes. From a keybinding: `omarchy-shell io.github.andriar.conduit-docker toggle`.

## Security and privacy
The widget runs `docker ps` to list. It starts, stops, unpauses, restarts or reads logs only when you ask. It never removes anything and makes no network requests of its own.

## Contributing
Run `scripts/check.sh`. The `Conduit*.qml` files and `Glyphs.js` are a pinned copy of the shared kit; update them with `scripts/sync-ui.sh`.

## License
MIT
