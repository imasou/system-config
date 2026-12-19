# Contributing

1. Fork the repository and create a branch.
2. Change `configuration.scm`, `home.scm` or `channels.scm`.
3. Check that it builds, without changing your system:
   ```bash
   guix system build configuration.scm
   guix home build home.scm
   ```
4. Open a pull request that describes the change and how you tested it.

## Style

- Follow the Guix coding style: 2-space indentation, `;` comments at the end of
  a line, `;;` comments on their own line.
- Prefer services and records from Guix or nonguix over custom code.
- Comment only what the code cannot say.

## Reporting issues

Include your hardware (CPU, GPU, disk), the output of `guix describe`, and the
full error from `guix system` or `guix home`.

## License

Contributions are licensed under GPL-3.0-or-later.
