#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Agrega al contrato OpenAPI las rutas nuevas de la tanda F1-F8.

El openapi.json es manual: este script lo actualiza de forma puntual para
que no se rompa el formato (el archivo esta en UTF-8 con 2 espacios de
sangria, como lo deja el editor del repo).
"""

import io
import json
import os

AQUI = os.path.dirname(os.path.abspath(__file__))
CONTRATO = os.path.abspath(
    os.path.join(AQUI, "..", "..", "laravel", "apparko-consola", "docs", "openapi.json")
)

ERROR = {"$ref": "#/components/schemas/RespuestaError"}


def error_en(descripcion):
    return {
        "description": descripcion,
        "content": {"application/json": {"schema": ERROR}},
    }


def principal():
    with io.open(CONTRATO, "r", encoding="utf-8") as archivo:
        return json.load(archivo)


def guarda(documento):
    with io.open(CONTRATO, "w", encoding="utf-8", newline="\n") as archivo:
        archivo.write(json.dumps(documento, indent=2, ensure_ascii=False))
        archivo.write(u"\n")


def agrega_patentes(documento):
    documento["paths"]["/patentes"]["post"] = {
        "tags": ["Cuenta"],
        "summary": "Guarda una patente del conductor",
        "description": (
            "La patente se normaliza: en mayusculas y sin guiones ni espacios, para que "
            "\"AB-CD-12\" y \"ab cd 12\" sean la misma. Si ya es de otro conductor se responde "
            "409: el auto puede estar en dos cuentas, pero el que la escribe tiene que ser el "
            "dueno. Si ya es de este conductor se devuelve la misma, sin duplicarla."
        ),
        "requestBody": {
            "required": True,
            "content": {
                "application/json": {
                    "schema": {
                        "type": "object",
                        "required": ["patente"],
                        "properties": {
                            "patente": {"type": "string", "maxLength": 12},
                            "tipo": {"type": "string", "maxLength": 40},
                        },
                    }
                }
            },
        },
        "responses": {
            "201": {},
            "200": {},
            "409": {
                "PATENTE_DE_OTRO_CONDUCTOR": error_en("La patente ya es de otro conductor")
            },
            "422": {"VALIDACION": error_en("Hay campos que revisar")},
        },
    }


def agrega_foto(documento):
    documento["paths"]["/fiscalizacion/infracciones/{infraccion}/foto"] = {
        "post": {
            "tags": ["Fiscalizacion y lectura"],
            "summary": "Adjunta la foto de evidencia",
            "description": (
                "El camino de la app cuando la subida de la foto falla: la infraccion quedo "
                "escrita y el fiscalizador la completa despues. Sin foto la infraccion queda "
                "\"Pendiente de foto\" y no cuenta como evasion."
            ),
            "requestBody": {
                "required": True,
                "content": {
                    "application/json": {
                        "schema": {
                            "type": "object",
                            "required": ["foto_base64"],
                            "properties": {
                                "foto_base64": {
                                    "type": "string",
                                    "description": (
                                        "La foto en base64. Se comprueban los bytes magicos: "
                                        "tiene que ser un JPEG o un PNG de hasta 5 MB."
                                    ),
                                },
                                "nombre": {"type": "string", "maxLength": 120},
                            },
                        }
                    }
                },
            },
            "responses": {
                "200": {},
                "404": {"NO_ENCONTRADO": {"description": "No existe esa infraccion"}},
                "422": {
                    "FOTO_INVALIDA": error_en(
                        "El archivo no es una foto, venia roto o era demasiado grande"
                    )
                },
            },
        },
        "get": {
            "tags": ["Fiscalizacion y lectura"],
            "summary": "La foto de una infraccion",
            "description": (
                "Se sirve por la API y no por el CDN: la foto de evidencia no puede quedar a la "
                "vista de cualquiera que sepa el nombre del archivo."
            ),
            "responses": {
                "200": {"description": "Los bytes de la foto"},
                "404": {"NO_ENCONTRADO": {"description": "Esa infraccion no tiene foto"}},
            },
        },
    }


def agrega_foto_ya_tomada(documento):
    """La evidencia de una infraccion levantada no se reemplaza.

    Se responde 409 cuando se intenta adjuntar una foto a una infraccion que
    ya tiene la suya: se cambia el hecho, no la foto que lo prueba. Y 409
    tambien cuando la infraccion ya fue anulada: la foto no la revive.
    """
    foto = documento["paths"].get("/fiscalizacion/infracciones/{infraccion}/foto")

    if not foto or "post" not in foto:
        return

    respuestas = foto["post"].setdefault("responses", {})
    respuestas["409"] = {
        "FOTO_YA_TOMADA": error_en("Esta infraccion ya tiene su foto de evidencia"),
        "INFRACCION_ANULADA": error_en("Esta infraccion ya fue anulada"),
    }


def agrega_precio_no_definido(documento):
    """Una zona sin tarifa no tiene minutos que calcular.

    Se responde 422 en vez de dejar que el servidor se caiga con una division
    por cero.
    """
    extender = documento["paths"].get("/estadias/{estadia}/extender")

    if not extender or "post" not in extender:
        return

    respuestas = extender["post"].setdefault("responses", {})
    errores = respuestas.setdefault("422", {})
    errores["PRECIO_NO_DEFINIDO"] = error_en("La zona no tiene un precio de minuto definido")


def agrega_foto_a_la_infraccion(documento):
    propiedades = documento["paths"]["/fiscalizacion/infracciones"]["post"]["requestBody"][
        "content"
    ]["application/json"]["schema"]["properties"]
    propiedades["foto_base64"] = {
        "type": "string",
        "description": (
            "La foto de evidencia en base64. Si viene, la infraccion nace levantada; si no, "
            "queda pendiente de foto."
        ),
    }
    propiedades["foto_nombre"] = {"type": "string", "maxLength": 120}


def agrega_filtro_patente(documento):
    recientes = documento["paths"]["/estadias/recientes"]
    if not recientes.get("get"):
        return

    existentes = recientes["get"].get("parameters", [])

    ya_esta = any(p.get("name") == "patente" for p in existentes)

    if not ya_esta:
        existentes.insert(
            0,
            {
                "name": "patente",
                "in": "query",
                "required": False,
                "description": (
                    "Filtra los movimientos de una sola patente. Se comparan las dos formas, "
                    "con y sin guiones."
                ),
                "schema": {"type": "string"},
            },
        )

    recientes["get"]["parameters"] = existentes


def agrega_extension_por_monto(documento):
    extender = documento["paths"]["/estadias/{estadia}/extender"]
    if not extender.get("post"):
        return

    esquema = extender["post"]["requestBody"]["content"]["application/json"]["schema"]

    propiedades = esquema.get("properties", {})
    propiedades["monto"] = {
        "type": "integer",
        "description": (
            "El monto en pesos de la recarga. Los minutos que alcanza sale de el: "
            "intdiv(monto, precio_minuto)."
        ),
    }
    propiedades["minutos"] = {
        "type": "integer",
        "description": "Los minutos, para la version de la app que todavia los manda.",
    }
    esquema["properties"] = propiedades
    esquema["required"] = []

    extender["post"]["description"] = (
        "La extension es una recarga de plata, no una cantidad de minutos: el conductor aprieta "
        "un monto y la plataforma le dice cuantos minutos le alcanza. El tiempo es consecuencia "
        "del dinero, no al reves."
    )


def main():
    documento = principal()

    agrega_patentes(documento)
    agrega_foto(documento)
    agrega_foto_ya_tomada(documento)
    agrega_precio_no_definido(documento)
    agrega_foto_a_la_infraccion(documento)
    agrega_filtro_patente(documento)
    agrega_extension_por_monto(documento)

    guarda(documento)

    print("Contrato actualizado: %s" % CONTRATO)
    print("  Rutas: %d" % len(documento["paths"]))
    print("  /patentes: %s" % ", ".join(sorted(documento["paths"]["/patentes"].keys())))
    print(
        "  /fiscalizacion/infracciones/{infraccion}/foto: %s"
        % ", ".join(
            sorted(documento["paths"]["/fiscalizacion/infracciones/{infraccion}/foto"].keys())
        )
    )


if __name__ == "__main__":
    main()
