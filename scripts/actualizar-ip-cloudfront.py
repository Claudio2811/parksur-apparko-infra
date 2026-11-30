"""Refresca la lista de IP por las que CloudFront le habla a la instancia.

Lightsail no entiende de prefix lists gestionados de AWS: el firewall pide
las IP de una por una. La lista de CloudFront cambia (se amplia y se
recorta), asi que hay que volver a traerla de vez en cuando.

    python aws/scripts/actualizar-ip-cloudfront.py

Deja el resultado en `aws/cloudfront-ips.json`, que es lo que lee
`lightsail.tf`. Después hay que aplicar:

    cd aws && terraform apply

Mientras la lista no se refresque, la consola puede quedar sin acceso si
CloudFront cambia sus rangos: por eso el script avisa cuando la lista se
movió.
"""

from __future__ import annotations

import json
import os
import sys
import urllib.request
from datetime import datetime, timezone

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

ORIGEN = "https://ip-ranges.amazonaws.com/ip-ranges.json"
ARCHIVO = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "cloudfront-ips.json",
)


def trae_los_rangos() -> list[str]:
    with urllib.request.urlopen(ORIGEN, timeout=30) as respuesta:
        datos = json.load(respuesta)

    rangos = {
        p["ip_prefix"]
        for p in datos["prefixes"]
        if p["service"] == "CLOUDFRONT_ORIGIN_FACING"
    }

    return sorted(rangos, key=lambda c: tuple(int(o) for o in c.split("/")[0].split(".")))


def main() -> int:
    rangos = trae_los_rangos()
    if not rangos:
        print("No se trajo ninguna IP: no se toca el archivo.")
        return 1

    antes: list[str] = []
    if os.path.exists(ARCHIVO):
        with open(ARCHIVO, encoding="utf-8") as f:
            antes = json.load(f).get("ipv4", [])

    documento = {
        "actualizado": datetime.now(timezone.utc).strftime("%Y-%m-%d"),
        "servicio": "CLOUDFRONT_ORIGIN_FACING",
        "nota": "Las IP por las que CloudFront le habla a la instancia. "
                "La refresca scripts/actualizar-ip-cloudfront.py.",
        "ipv4": rangos,
    }

    with open(ARCHIVO, "w", encoding="utf-8") as f:
        json.dump(documento, f, indent=2, ensure_ascii=False)
        f.write("\n")

    nuevos = [r for r in rangos if r not in antes]
    salidas = [r for r in antes if r not in rangos]

    print("  cloudfront-ips.json actualizado")
    print("     rangos: %d" % len(rangos))
    if nuevos:
        print("     nuevos: %d" % len(nuevos))
    if salidas:
        print("     que ya no estan: %d" % len(salidas))
    if not nuevos and not salidas:
        print("     (la lista no cambio)")

    if nuevos or salidas:
        print()
        print("  Ahora hay que aplicar, o el firewall queda con la lista vieja:")
        print("     cd aws && terraform apply")

    return 0


if __name__ == "__main__":
    sys.exit(main())
