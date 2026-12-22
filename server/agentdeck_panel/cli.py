"""Command line for the AgentDeck panel.

    agentdeck-panel set-password --db PATH [--password-stdin]
    agentdeck-panel serve --db PATH [--host 127.0.0.1] [--port 8790] [--production]
    agentdeck-panel status --db PATH
    agentdeck-panel backup --db PATH --out FILE
    agentdeck-panel restore --db PATH --from FILE [--keep-previous FILE]
    agentdeck-panel version

The password is read with a hidden prompt (or from stdin for automation) and is
never echoed or logged. `status`, `backup` and `restore` print counts only, and
`restore` must run with the panel service stopped.
"""

import argparse
import getpass
import json
import logging
import os
import sys

from . import PANEL_VERSION
from .maintenance import MaintenanceError, backup_database, inspect_database, restore_database
from .server import PanelConfigError, PanelService
from .store import MIN_PASSWORD_LENGTH, PanelStore

DEFAULT_DB = "/var/lib/agentdeck/panel/panel.db"


def _read_password(from_stdin: bool) -> str:
    if from_stdin:
        return sys.stdin.readline().rstrip("\r\n")
    first = getpass.getpass("Contraseña del panel: ")
    second = getpass.getpass("Repetila: ")
    if first != second:
        raise SystemExit("Las contraseñas no coinciden.")
    return first


def _maintenance(args) -> int:
    try:
        if args.command == "status":
            result = inspect_database(args.db)
        elif args.command == "backup":
            result = backup_database(args.db, args.out)
        else:
            result = restore_database(args.source, args.db, args.keep_previous)
    except MaintenanceError as error:
        print(str(error), file=sys.stderr)
        return 1
    except OSError as error:
        print(f"No se pudo completar la operación: {error.strerror or error}", file=sys.stderr)
        return 1
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(prog="agentdeck-panel")
    sub = parser.add_subparsers(dest="command", required=True)
    pw = sub.add_parser("set-password", help="define o cambia la contraseña del propietario")
    pw.add_argument("--db", default=DEFAULT_DB)
    pw.add_argument("--password-stdin", action="store_true")
    serve = sub.add_parser("serve", help="sirve el panel y la API en loopback")
    serve.add_argument("--db", default=DEFAULT_DB)
    serve.add_argument("--host", default="127.0.0.1")
    serve.add_argument("--port", type=int, default=8790)
    serve.add_argument("--production", action="store_true",
                       help="cookies Secure y HSTS; requiere HTTPS delante (Caddy)")
    status = sub.add_parser("status", help="valida la base y muestra conteos (sin secretos)")
    status.add_argument("--db", default=DEFAULT_DB)
    backup = sub.add_parser("backup", help="copia consistente de la base, aunque el panel esté sirviendo")
    backup.add_argument("--db", default=DEFAULT_DB)
    backup.add_argument("--out", required=True)
    restore = sub.add_parser("restore", help="reemplaza la base por una copia (con el servicio detenido)")
    restore.add_argument("--db", default=DEFAULT_DB)
    restore.add_argument("--from", dest="source", required=True)
    restore.add_argument("--keep-previous", default=None,
                         help="dónde dejar la base actual (por defecto, junto a ella)")
    sub.add_parser("version")
    args = parser.parse_args(argv)

    if args.command == "version":
        print(f"agentdeck-panel {PANEL_VERSION}")
        return 0
    # Databases, backups and journals are private to the user that runs the command.
    previous_umask = os.umask(0o077)
    try:
        return _run(args)
    finally:
        os.umask(previous_umask)


def _run(args) -> int:
    if args.command in ("status", "backup", "restore"):
        return _maintenance(args)

    store = PanelStore(args.db)
    try:
        if args.command == "set-password":
            password = _read_password(args.password_stdin)
            if len(password) < MIN_PASSWORD_LENGTH:
                print(f"Usá al menos {MIN_PASSWORD_LENGTH} caracteres.", file=sys.stderr)
                return 2
            store.set_owner_password(password)
            print("Contraseña guardada. Las sesiones abiertas se cerraron.")
            return 0

        logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
        try:
            service = PanelService(store, host=args.host, port=args.port, production=args.production)
        except PanelConfigError as error:
            print(f"Configuración insegura: {error}", file=sys.stderr)
            return 2
        if not store.has_owner():
            print("Aviso: todavía no hay contraseña. Ejecutá set-password antes de iniciar sesión.",
                  file=sys.stderr)
        print(f"Panel en http://{args.host}:{args.port}", flush=True)
        try:
            service.serve_forever()
        except KeyboardInterrupt:
            pass
        return 0
    finally:
        store.close()


if __name__ == "__main__":
    sys.exit(main())
