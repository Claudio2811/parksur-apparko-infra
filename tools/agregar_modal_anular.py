#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Agrega el modal de confirmar la anulacion de una infraccion.

Es el paso intermedio entre el boton "Anular infraccion" y la llamada al
servidor: el operador ve que va a pasar y puede cancelar.

El archivo (console.js) esta en UTF-8 con acentos: se lee y se escribe en
UTF-8, sin tocar nada mas.
"""

import io
import os

AQUI = os.path.dirname(os.path.abspath(__file__))
CONSOLA = os.path.abspath(
    os.path.join(AQUI, "..", "..", "laravel", "apparko-consola", "public", "js", "console.js")
)

# El modal se inserta justo antes de modalDesactivarZona.
ANCLA = """  function modalDesactivarZona(id) {"""

MODAL = """  function modalAnularInfraccion(id) {
    var i = E.datos.infracciones.filter(function (x) { return x.id === id; })[0];
    if (!i) return;
    if (i.estado === "Anulada") return;
    abrirModal("anular-infraccion-" + id,
      '<div class="small muted" style="margin-bottom:12px">' + esc(i.patente) + " \\u00b7 " +
      esc(i.zona) + " \\u00b7 " + esc(i.hecho) + "</div>" +
      '<div class="alert warn">' + icono("alerta") +
      '<div class="grow"><b>Antes de anular.</b> La infraccion queda anulada: deja de ser ' +
      "deuda y deja de contar como evasion. No se borra nada: queda el registro con su " +
      "numero, su evidencia y la hora de la anulacion.</div></div>" +
      '<div class="hint">La accion queda anotada en la auditoria, con tu nombre.</div>',
      '<button class="btn btn-outline btn-sm" data-accion="cerrar-modal">Cancelar</button>' +
      '<button class="btn btn-primary btn-sm" data-accion="confirmar-anular-infraccion" data-id="' +
      i.id + '">Anular la infraccion</button>');
  }

"""

# La accion que confirma y llama al servidor.
ACCION_ANTES = """    else if (a === "anular-infraccion") { modalAnularInfraccion(id); }"""

ACCION_DESPUES = """    else if (a === "anular-infraccion") { modalAnularInfraccion(id); }
    else if (a === "confirmar-anular-infraccion") {
      if (servidor()) {
        aplicarEnServidor("infraccion-anular", { id: id });
        return;
      }
      // Sin servidor (la maqueta estatica): la infraccion se anula en
      // memoria, para que la pantalla muestre lo mismo.
      var inf = E.datos.infracciones.filter(function (x) { return x.id === id; })[0];
      if (inf) {
        inf.estado = "Anulada";
        auditar("Anuló una infracci\\u00f3n", inf.id + " \\u00b7 " + inf.patente);
        avisar("La infracci\\u00f3n " + inf.id + " qued\\u00f3 anulada.", "ok");
        cerrarModal(); render();
      }
    }"""


def main():
    with io.open(CONSOLA, "r", encoding="utf-8", newline="") as archivo:
        contenido = archivo.read()

    # La guarda mira el nombre de la funcion: el boton y la accion usan
    # "anular-infraccion", que ya existia cuando se agrega el modal.
    if "function modalAnularInfraccion" in contenido:
        print("El modal de anular ya esta en la consola: no se toca nada.")
        return

    if ANCLA not in contenido:
        raise SystemExit("No se encontro el punto de insercion del modal.")

    contenido = contenido.replace(ANCLA, MODAL + ANCLA, 1)

    if ACCION_ANTES not in contenido:
        raise SystemExit("No se encontro la accion de anular.")

    contenido = contenido.replace(ACCION_ANTES, ACCION_DESPUES, 1)

    with io.open(CONSOLA, "w", encoding="utf-8", newline="") as archivo:
        archivo.write(contenido)

    print("Consola actualizada con el modal de anular: %s" % CONSOLA)


if __name__ == "__main__":
    main()
