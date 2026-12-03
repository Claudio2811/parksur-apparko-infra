#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Le muestra al operador cuando una infraccion todavia no tiene foto.

Sin evidencia la infraccion no esta firme: no se cobra y no cuenta como
evasion. El operador tiene que verlo, porque es el trabajo que le falta
al fiscalizador.

El archivo (console.js) esta en UTF-8 con acentos: se lee y se escribe en
UTF-8, sin tocar nada mas.
"""

import io
import os

AQUI = os.path.dirname(os.path.abspath(__file__))
CONSOLA = os.path.abspath(
    os.path.join(AQUI, "..", "..", "laravel", "apparko-consola", "public", "js", "console.js")
)

# El aviso va justo debajo de los chips del estado.
ANCLA = """      chip(i.tipo, "muted") + "</div>" +
"""

AVISO = """      chip(i.tipo, "muted") + "</div>" +
      (i.sin_evidencia ? '<div class="alert warn" style="margin-bottom:12px">' + icono("alerta") +
        '<div class="grow"><b>Sin evidencia.</b> Esta infraccion todavia no tiene foto: ' +
        "no se puede cobrar ni cuenta como evasion hasta que el fiscalizador la adjunte.</div></div>" : "") +
"""


def main():
    with io.open(CONSOLA, "r", encoding="utf-8", newline="") as archivo:
        contenido = archivo.read()

    if "sin_evidencia" in contenido:
        print("El aviso de evidencia ya esta en la consola: no se toca nada.")
        return

    if ANCLA not in contenido:
        raise SystemExit("No se encontro el punto de insercion del aviso.")

    contenido = contenido.replace(ANCLA, AVISO, 1)

    with io.open(CONSOLA, "w", encoding="utf-8", newline="") as archivo:
        archivo.write(contenido)

    print("Consola actualizada con el aviso de evidencia: %s" % CONSOLA)


if __name__ == "__main__":
    main()
