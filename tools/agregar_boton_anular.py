#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Agrega el boton de anular infraccion a la consola.

El boton vive en el modal de la infraccion (console.js) y llama a la
operacion "infraccion-anular" del servidor. El archivo esta en UTF-8 con
acentos: se lee y se escribe en UTF-8, sin tocar nada mas.
"""

import io
import os

AQUI = os.path.dirname(os.path.abspath(__file__))
CONSOLA = os.path.abspath(
    os.path.join(AQUI, "..", "..", "laravel", "apparko-consola", "public", "js", "console.js")
)

# El pie del modal de la infraccion: hoy solo tiene cerrar y ver el listado.
PIE_ANTES = """      '<button class="btn btn-outline btn-sm" data-accion="cerrar-modal">Cerrar</button>' +
      '<button class="btn btn-primary btn-sm" data-accion="ir" data-seccion="infracciones">Ver el listado</button>');
  }"""

# Con el boton de anular. Solo aparece si la infraccion no esta anulada:
# anular dos veces no tiene sentido.
PIE_DESPUES = """      '<button class="btn btn-outline btn-sm" data-accion="cerrar-modal">Cerrar</button>' +
      (i.estado === "Anulada" ? "" :
        '<button class="btn btn-outline btn-sm" data-accion="anular-infraccion" data-id="' + i.id + '">' +
        "Anular infracci\\u00f3n</button>") +
      '<button class="btn btn-primary btn-sm" data-accion="ir" data-seccion="infracciones">Ver el listado</button>');
  }"""

# La accion que confirma el borrado.
ACCION_ANTES = """    else if (a === "ver-infraccion") { modalInfraccion(id); }"""

ACCION_DESPUES = """    else if (a === "ver-infraccion") { modalInfraccion(id); }
    else if (a === "anular-infraccion") { modalAnularInfraccion(id); }"""


def main():
    with io.open(CONSOLA, "r", encoding="utf-8", newline="") as archivo:
        contenido = archivo.read()

    if "anular-infraccion" in contenido:
        print("El boton de anular ya esta en la consola: no se toca nada.")
        return

    for antes, despues, nombre in (
        (PIE_ANTES, PIE_DESPUES, "el boton del modal"),
        (ACCION_ANTES, ACCION_DESPUES, "la accion"),
    ):
        if antes not in contenido:
            raise SystemExit("No se encontro %s: el archivo cambio." % nombre)
        contenido = contenido.replace(antes, despues, 1)

    with io.open(CONSOLA, "w", encoding="utf-8", newline="") as archivo:
        archivo.write(contenido)

    print("Consola actualizada: %s" % CONSOLA)


if __name__ == "__main__":
    main()
