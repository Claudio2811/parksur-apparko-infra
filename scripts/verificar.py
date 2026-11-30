#!/usr/bin/env python3
"""Apparko · comprueba que la consola publicada responde como debe.

    python aws/scripts/verificar.py https://consola.tudominio.cl
    python aws/scripts/verificar.py https://dxxxx.cloudfront.net --demo

Sin dependencias: solo la biblioteca estandar de Python. Comprueba la salud,
el login, que sin sesion no se entra, y (con --demo apagado) que la version
publicada no manda las cuentas de prueba al navegador.

Sale con codigo 0 si todo esta bien; con 1 si algo fallo.
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

VERDE = "\033[32m"
ROJO = "\033[31m"
FIN = "\033[0m"

# Donde esta el estado de Terraform: de ahi sale la IP de la instancia.
STATE = Path(__file__).resolve().parent.parent / "terraform.tfstate"

# La llave con que se entra a la maquina de AWS.
LLAVE_SSH = "/root/.ssh/apparko_ed25519"


def ip_de_instancia() -> str:
    """La IP de la instancia, leida del estado de Terraform."""
    try:
        with STATE.open(encoding="utf-8") as f:
            doc = json.load(f)
    except (OSError, ValueError):
        return ""

    valor = doc.get("outputs", {}).get("ip_fija", {}).get("value", "")
    return str(valor)


def clave_api_de_instancia(ip: str, usuario: str = "ubuntu", dir_app: str = "/opt/apparko") -> str:
    """La clave de la API, leida del .env de la instancia por ssh.

    En produccion la clave no tiene valor por defecto: vive en el servidor.
    Sin ella, la comprobacion de la API no se puede hacer y el verificador
    queda con dos chequeos menos (no es un defecto del producto: es que la
    clave no esta en el ambiente de quien verifica).

    El valor no se imprime nunca.
    """
    if not ip:
        return ""

    remoto = (
        f"grep -E '^APPARKO_API_CLAVE_DEV=' {dir_app}/.env | head -1 | cut -d= -f2- | tr -d '\\r\\n'"
    )
    comando = (
        "ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "
        f"-i {LLAVE_SSH} {usuario}@{ip} \"{remoto}\""
    )

    try:
        salida = subprocess.run(
            ["wsl.exe", "-u", "root", "-e", "bash", "-c", comando],
            capture_output=True,
            text=True,
            timeout=45,
        )
    except (OSError, subprocess.SubprocessError):
        return ""

    if salida.returncode != 0:
        return ""

    return salida.stdout.strip()


def pedir(url: str, metodo: str = "GET", datos: dict | None = None) -> tuple[int, str, dict]:
    """Un pedido HTTP, con su codigo, su cuerpo y sus cabeceras."""
    cuerpo = urllib.parse.urlencode(datos).encode() if datos else None
    peticion = urllib.request.Request(url, data=cuerpo, method=metodo)

    if cuerpo:
        peticion.add_header("Content-Type", "application/x-www-form-urlencoded")

    try:
        with urllib.request.urlopen(peticion, timeout=30) as respuesta:
            return respuesta.status, respuesta.read().decode("utf-8", "replace"), dict(respuesta.headers)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace"), dict(e.headers)
    except urllib.error.URLError as e:
        return 0, str(e.reason), {}


def pedirJson(
    url: str,
    metodo: str = "GET",
    datos: dict | None = None,
    cabeceras: dict | None = None,
) -> tuple[int, str, dict]:
    """Un pedido con JSON de ida y de vuelta, con las cabeceras que se pidan."""
    cuerpo = json.dumps(datos).encode() if datos is not None else None
    peticion = urllib.request.Request(url, data=cuerpo, method=metodo)

    if cuerpo is not None:
        peticion.add_header("Content-Type", "application/json")

    peticion.add_header("Accept", "application/json")

    for nombre, valor in (cabeceras or {}).items():
        peticion.add_header(nombre, valor)

    try:
        with urllib.request.urlopen(peticion, timeout=30) as respuesta:
            return respuesta.status, respuesta.read().decode("utf-8", "replace"), dict(respuesta.headers)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace"), dict(e.headers)
    except urllib.error.URLError as e:
        return 0, str(e.reason), {}


def pedirSinRedireccion(url: str) -> tuple[int, str, dict]:
    """Un pedido que NO sigue las redirecciones: para mirar el codigo y a donde va."""
    class SinRedireccion(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: ANN001
            return None

    opuesto = urllib.request.build_opener(SinRedireccion)
    try:
        with opuesto.open(urllib.request.Request(url), timeout=30) as respuesta:
            return respuesta.status, respuesta.read().decode("utf-8", "replace"), dict(respuesta.headers)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace"), dict(e.headers)
    except urllib.error.URLError as e:
        return 0, str(e.reason), {}


class Comprobador:
    def __init__(self) -> None:
        self.bien = 0
        self.mal = 0

    def mira(self, nombre: str, ok: bool, detalle: str = "") -> None:
        marca = f"{VERDE}bien{FIN}" if ok else f"{ROJO}mal{FIN}"
        print(f"  [{marca}] {nombre}" + (f"  · {detalle}" if detalle else ""))
        if ok:
            self.bien += 1
        else:
            self.mal += 1


def main() -> int:
    parser = argparse.ArgumentParser(description="Comprueba la consola publicada de Apparko.")
    parser.add_argument("url", help="La direccion base, sin la barra final")
    parser.add_argument(
        "--demo",
        action="store_true",
        help="La maqueta esta encendida: las cuentas de prueba se esperan",
    )
    parser.add_argument(
        "--ssh",
        default="",
        help="La IP de la instancia. Si se da, la clave de la API se lee de ahi por ssh.",
    )
    parser.add_argument(
        "--ssh-usuario",
        default="ubuntu",
        help="El usuario de ssh de la instancia",
    )
    args = parser.parse_args()

    base = args.url.rstrip("/")
    c = Comprobador()

    print(f"\nApparko · comprobando {base}\n")

    # 1. La salud.
    codigo, cuerpo, cabeceras = pedir(f"{base}/up")
    c.mira("la consola responde en /up", codigo == 200, f"codigo {codigo}")

    # 2. El login.
    codigo, cuerpo, cabeceras = pedir(f"{base}/login")
    c.mira("el login carga", codigo == 200 and "Entrar a la consola" in cuerpo, f"codigo {codigo}")
    c.mira("el css llega", "console.css" in cuerpo)

    # 3. El motor y los datos se sirven.
    #
    # La marca se mira con el nombre global que exporta el motor
    # (APPARKO_CONSOLA) y no con el nombre del producto: el producto se
    # renombro y el chequeo se dejo de dar.
    codigo_motor, motor, _ = pedir(f"{base}/js/console.js")
    c.mira("el motor llega", codigo_motor == 200 and "APPARKO_CONSOLA" in motor, f"codigo {codigo_motor}")

    # 4. Sin sesion no se entra: /consola tiene que mandar al login.
    codigo, _, cabeceras = pedirSinRedireccion(f"{base}/consola")
    destino = cabeceras.get("Location", cabeceras.get("location", ""))
    c.mira("sin sesion, /consola vuelve al login", codigo in (301, 302, 303, 307) and "/login" in destino,
           f"codigo {codigo} -> {destino}")

    # 5. La maqueta: encendida o apagada.
    if args.demo:
        c.mira("las cuentas de prueba se muestran", "admin / apparko" in cuerpo)
        c.mira("las cuentas de prueba se cargan", "cuentas-demo.js" in cuerpo)
    else:
        c.mira("las cuentas de prueba NO se muestran", "admin / apparko" not in cuerpo)
        c.mira("las cuentas de prueba NO se cargan", "cuentas-demo.js" not in cuerpo)

        # El archivo de datos, solo por si acaso.
        codigo, datos, _ = pedir(f"{base}/js/datos.js")
        c.mira("datos.js no lleva claves", codigo == 200 and "claves" not in datos)

    # 6. Una clave mala no entra.
    codigo, cuerpo, _ = pedir(
        f"{base}/login",
        metodo="POST",
        datos={"usuario": "quien-sea", "clave": "lo-que-sea", "_token": "invalido"},
    )
    c.mira("una clave mala no entra", codigo in (302, 419, 422), f"codigo {codigo}")

    # 7. La API. El token va en la cabecera Authorization: si el borde la
    # saca, las apps no entran nunca. Esto no lo delata la consola (ella
    # usa sesion), asi que se comprueba aparte.
    #
    # La clave de la API no vive en el codigo: sale del ambiente
    # (APPARKO_API_CLAVE_DEV). En produccion no hay valor por defecto, asi
    # que sin esa variable esta comprobacion no se puede hacer. Si no esta en
    # el ambiente, se lee de la instancia por ssh: el valor no se imprime.
    clave_api = os.environ.get("APPARKO_API_CLAVE_DEV", "")
    token = ""

    if not clave_api:
        ip = args.ssh or os.environ.get("AWS_IP", "") or ip_de_instancia()
        clave_api = clave_api_de_instancia(ip, args.ssh_usuario)
        if clave_api:
            print(f"  la clave de la API se leyo de la instancia {ip} (no se imprime)")

    if not clave_api:
        c.mira(
            "la API entra y devuelve token",
            False,
            "falta APPARKO_API_CLAVE_DEV en el ambiente (y no se pudo leer de la instancia)",
        )

    for tipo, cuenta in (("conductor", "C-001"), ("comercio", "CO-VIT-12"), ("fiscalizador", "F-001")):
        if not clave_api:
            break

        codigo, cuerpo, _ = pedirJson(
            f"{base}/api/v1/auth/login",
            metodo="POST",
            datos={"tipo": tipo, "cuenta": cuenta, "clave": clave_api},
        )

        try:
            token = json.loads(cuerpo).get("data", {}).get("access_token", "")
        except (ValueError, AttributeError):
            token = ""

        if token:
            break

    if clave_api:
        c.mira("la API entra y devuelve token", bool(token), f"codigo {codigo}")

    if token:
        codigo, cuerpo, _ = pedirJson(
            f"{base}/api/v1/monedero",
            cabeceras={"Authorization": f"Bearer {token}"},
        )
        compacto = cuerpo.replace(" ", "").replace("\n", "")
        c.mira(
            "el token llega al origen (Authorization)",
            codigo == 200 and '"ok":true' in compacto,
            f"codigo {codigo}",
        )

        # La clave de idempotencia tambien es una cabecera: si el borde la
        # saca, toda operacion de dinero se rechaza. Se prueba con datos que
        # no valen (un conductor que no existe), asi que no se mueve nada:
        # si la cabecera llega, el error es de validacion (422) y no de
        # cabecera faltante (400).
        codigo, cuerpo, _ = pedirJson(
            f"{base}/api/v1/comercios/cobrar",
            metodo="POST",
            datos={"conductor_id": "NO-EXISTE", "patente": "AA-00-00", "minutos": 1},
            cabeceras={"Authorization": f"Bearer {token}", "Idempotency-Key": "verificacion-1"},
        )
        c.mira(
            "la clave de idempotencia llega (Idempotency-Key)",
            codigo in (404, 422) and "IDEMPOTENCIA_REQUERIDA" not in cuerpo,
            f"codigo {codigo}",
        )
    else:
        c.mira("el token llega al origen (Authorization)", False, "no hay token para probar")

    # El token que se pidio para estas pruebas se revoca al terminar: si se
    # queda vivo, la consola ve un conductor mas con la app abierta y la base
    # se llena de tokens que nadie usa.
    if token:
        pedirJson(
            f"{base}/api/v1/auth/logout",
            metodo="POST",
            datos={},
            cabeceras={"Authorization": f"Bearer {token}"},
        )

    # 8. El borde.
    if "x-cache" in {k.lower() for k in cabeceras}:
        c.mira("la respuesta pasa por CloudFront", True, str(cabeceras.get("x-cache", "")))
    else:
        c.mira("la respuesta pasa por CloudFront", False, "sin cabecera x-cache (¿se llego directo a la instancia?)")

    print(f"\n{c.bien} bien, {c.mal} mal\n")
    return 1 if c.mal else 0


if __name__ == "__main__":
    sys.exit(main())
