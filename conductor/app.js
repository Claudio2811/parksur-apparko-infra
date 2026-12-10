/*
 * ParksurPlus Conductor: la maqueta web del conductor.
 *
 * Habla con la API de verdad y escribe en la base de la demo. Lo que esta
 * maqueta muestra de las observaciones del cliente:
 *
 *  - **Registro por pasos**: primero la cuenta (sin patente) y después la
 *    patente, con el token que devuelve el alta.
 *  - **Listar las patentes**: las del conductor, con su tipo, y agregar otra.
 *  - **Más montos de recarga**: los botones salen de `GET /recargas/montos`;
 *    la app no escribe la lista.
 *  - **Comprobante por correo**: al recargar, el servidor le manda el
 *    comprobante al correo del conductor.
 *  - **Credenciales precargadas**: la cuenta de la demo y la clave de la API
 *    quedan escritas para entrar con un clic.
 */
(function () {
  'use strict';

  // ========================================================================
  // DONDE VA LA URL DE LA API
  //
  // La maqueta habla con la API de Apparko. Sin tocar nada, usa la API de la
  // demo que esta escrita mas abajo. Para apuntarla a otra API (la de una
  // instalacion propia, por ejemplo), pon la URL en el config.js que va al
  // lado de este archivo:
  //
  //   window.APPARKO_API_BASE = 'http://127.0.0.1:8000/api/v1';
  //
  // ========================================================================
  var API = window.APPARKO_API_BASE || 'https://d2nz0zd8k4ega4.cloudfront.net/api/v1';
  var CLAVES = Array.isArray(window.APPARKO_CLAVES)
    ? window.APPARKO_CLAVES.filter(function (c) { return !!c; })
    : [];
  var ALMACEN = 'parksur_conductor_demo';
  // El conductor entra con su correo y su clave propia: el id (C-001) ya no
  // abre la puerta, porque la clave compartida de la API es de todos y con
  // ella se entraba a cualquier cuenta. La clave de la API (CLAVES) es la de
  // las apps de fiscalizacion, no la del conductor.
  var CUENTA_DEMO = 'tomas.perez@email.cl';
  var CLAVE_DEMO = 'apparko';
  var MEDIOS = ['Mercado Pago', 'Fintoc'];

  function estadoInicial() {
    return {
      pantalla: 'ingreso',
      cargando: false,
      sesion: null,
      cuenta: CUENTA_DEMO,
      claveEscrita: '',
      avisoRed: null,
      error: null,
      exito: null,
      // El alta por pasos.
      alta: { nombre: '', rut: '', email: '', patente: '' },
      pasoAlta: 1,
      // La cuenta.
      nombre: '',
      email: '',
      saldo: 0,
      estado: '',
      patentes: [],
      patenteNueva: '',
      montos: [],
      minimo: 0,
      maximo: 0,
      montoElegido: null,
      medio: MEDIOS[0],
      recarga: null
    };
  }

  var E = estadoInicial();

  // ------------------------------------------------------------- utiles

  function nuevaClave() {
    if (window.crypto && typeof window.crypto.randomUUID === 'function') {
      return window.crypto.randomUUID();
    }
    return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, function (c) {
      var r = (Math.random() * 16) | 0;
      return (c === 'x' ? r : (r & 0x3) | 0x8).toString(16);
    });
  }

  function esc(texto) {
    return String(texto === null || texto === undefined ? '' : texto)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }

  function pesos(monto) {
    var n = Number(monto) || 0;
    return '$ ' + n.toLocaleString('es-CL');
  }

  function normalizarPatente(texto) {
    return String(texto || '')
      .toUpperCase()
      .split('')
      .filter(function (c) { return /[A-Z0-9]/.test(c); })
      .join('');
  }

  // ---------------------------------------------------------- la sesion

  function guardado() {
    try {
      return JSON.parse(window.localStorage.getItem(ALMACEN) || '{}') || {};
    } catch (e) {
      return {};
    }
  }

  function escribir(objeto) {
    try {
      window.localStorage.setItem(ALMACEN, JSON.stringify(objeto));
    } catch (e) {
      /* sin almacenamiento la sesion dura lo que dura la pestana */
    }
  }

  function guardar(cambios) {
    var g = guardado();
    Object.keys(cambios).forEach(function (k) { g[k] = cambios[k]; });
    escribir(g);
  }

  // ------------------------------------------------------------- la API

  function ErrorApi(codigo, mensaje, estado) {
    this.codigo = codigo;
    this.mensaje = mensaje;
    this.estado = estado;
  }

  function ErrorRed(mensaje) {
    this.red = true;
    this.mensaje = mensaje;
  }

  /**
   * El token guardado ya no sirve (caducó, se revocó o se reinició la demo).
   *
   * Se borra la sesión guardada y se vuelve al ingreso: si no, la pantalla
   * queda con un aviso y el usuario no tiene de dónde volver a entrar.
   */
  function cerrarSesionLocal() {
    try { window.localStorage.removeItem(ALMACEN); } catch (e) { /* nada */ }
    E.sesion = null;
    E.cuenta = CUENTA_DEMO;
    E.pantalla = 'ingreso';
    E.cargando = false;
    E.patentes = [];
    E.montos = [];
    E.recarga = null;
  }

  function pedir(metodo, ruta, opciones) {
    opciones = opciones || {};
    var cabeceras = { Accept: 'application/json' };
    if (opciones.cuerpo) cabeceras['Content-Type'] = 'application/json; charset=utf-8';
    if (opciones.token) cabeceras.Authorization = 'Bearer ' + opciones.token;
    if (opciones.clave) cabeceras['Idempotency-Key'] = opciones.clave;

    var control = typeof AbortController === 'function' ? new AbortController() : null;
    var reloj = null;
    if (control) {
      reloj = setTimeout(function () { control.abort(); }, opciones.espera || 30000);
    }

    return fetch(API + ruta, {
      method: metodo,
      headers: cabeceras,
      body: opciones.cuerpo ? JSON.stringify(opciones.cuerpo) : undefined,
      signal: control ? control.signal : undefined
    }).then(function (respuesta) {
      if (reloj) clearTimeout(reloj);
      return respuesta.text().then(function (texto) {
        var json = null;
        try { json = JSON.parse(texto); } catch (e) { json = null; }
        if (!json || typeof json !== 'object') {
          throw new ErrorApi('RESPUESTA_INVALIDA', 'La API contesto algo que no se entiende.', respuesta.status);
        }
        if (json.ok === false) {
          var err = json.error || {};
          if (respuesta.status === 401 && opciones.token) cerrarSesionLocal();
          throw new ErrorApi(
            err.codigo || 'ERROR',
            err.mensaje || 'La API no pudo completar la operacion.',
            respuesta.status
          );
        }
        return json.data;
      });
    }).catch(function (e) {
      if (reloj) clearTimeout(reloj);
      if (e instanceof ErrorApi || e instanceof ErrorRed) throw e;
      throw new ErrorRed('No se pudo comunicar con la API de ParkSur. Revisa la conexión e inténtalo de nuevo.');
    });
  }

  var api = {
    ingreso: function (cuenta, clave) {
      return pedir('POST', '/auth/login', { cuerpo: { tipo: 'conductor', cuenta: cuenta, clave: clave } });
    },
    registro: function (datos) {
      return pedir('POST', '/auth/registro', { cuerpo: datos });
    },
    salir: function (token) {
      return pedir('POST', '/auth/logout', { token: token, cuerpo: {} });
    },
    monedero: function (token) {
      return pedir('GET', '/monedero', { token: token });
    },
    ficha: function (token, patente) {
      return pedir('GET', '/atencion/ficha?patente=' + encodeURIComponent(patente), { token: token });
    },
    patentes: function (token) {
      return pedir('GET', '/patentes', { token: token });
    },
    guardarPatente: function (token, patente, tipo) {
      return pedir('POST', '/patentes', { token: token, cuerpo: { patente: patente, tipo: tipo || 'auto' } });
    },
    montos: function (token) {
      return pedir('GET', '/recargas/montos', { token: token });
    },
    recargar: function (token, monto, medio, clave) {
      return pedir('POST', '/recargas', { token: token, cuerpo: { monto: monto, medio: medio }, clave: clave });
    }
  };

  // --------------------------------------------------------- las vistas

  function avisos() {
    var html = '';
    if (E.avisoRed) {
      html += '<div class="aviso aviso-red" role="alert"><h3>Sin comunicación con la API</h3>' +
        '<div>' + esc(E.avisoRed) + '</div></div>';
    }
    if (E.error) {
      html += '<div class="aviso aviso-error" role="alert">' + esc(E.error) + '</div>';
    }
    if (E.exito) {
      html += '<div class="aviso aviso-ok" role="status">' + esc(E.exito) + '</div>';
    }
    return html;
  }

  function encabezado(titulo, subtitulo) {
    return '<div class="encabezado"><div><h1>' + esc(titulo) + '</h1>' +
      '<p class="sub">' + esc(subtitulo) + '</p></div>' +
      '<button type="button" class="btn-salir" data-accion="salir">Salir</button></div>' +
      (E.cargando ? '<div class="barra-carga"></div>' : '');
  }

  function campo(id, etiqueta, valor, tipo, extra) {
    return '<label class="campo"><span>' + esc(etiqueta) + '</span>' +
      '<input id="' + id + '" type="' + (tipo || 'text') + '" value="' + esc(valor === null || valor === undefined ? '' : valor) + '" ' +
      (extra || '') + '></label>';
  }

  function vistaIngreso() {
    return '<div class="login">' +
      '<div class="marca"><span class="cuadro">P+</span>' +
      '<span class="nombre">ParksurPlus<small>Conductor</small></span></div>' +
      '<p class="bajada">Tu saldo, tus patentes y tus recargas</p>' +
      '<div class="card">' +
      '<h2>Entra a tu cuenta</h2>' +
      '<p>Las credenciales de la demo ya están escritas.</p>' +
      avisos() +
      campo('cuenta', 'Cuenta', E.cuenta, 'text', 'autocomplete="username" autocapitalize="none" spellcheck="false"') +
      campo('clave', 'Clave', E.claveEscrita, 'password', 'autocomplete="current-password"') +
      '<button type="button" class="btn btn-azul" data-accion="ingresar"' + (E.cargando ? ' disabled' : '') + '>' +
      (E.cargando ? '<span class="girador"></span>' : 'Ingresar') + '</button>' +
      '<button type="button" class="btn-texto" data-accion="ir-alta">¿No tienes cuenta? Créala en dos pasos</button>' +
      '</div>' +
      '<p class="pie">Estacionamiento y monedero · ParksurPlus</p>' +
      '</div>';
  }

  function pasosAlta() {
    return '<div class="pasos">' +
      '<div class="paso' + (E.pasoAlta === 1 ? ' activo' : ' hecho') + '">1 · Tu cuenta</div>' +
      '<div class="paso' + (E.pasoAlta === 2 ? ' activo' : '') + '">2 · Tu patente</div>' +
      '</div>';
  }

  function vistaAlta() {
    var a = E.alta;

    if (E.pasoAlta === 1) {
      return '<div class="login">' +
        '<div class="marca"><span class="cuadro">P+</span>' +
        '<span class="nombre">ParksurPlus<small>Conductor</small></span></div>' +
        '<p class="bajada">Crear cuenta · paso 1 de 2</p>' +
        '<div class="card">' + pasosAlta() + avisos() +
        '<p>Primero la cuenta. La patente viene después: así no se te pide todo de una.</p>' +
        campo('alta-nombre', 'Nombre', a.nombre, 'text', 'autocomplete="name"') +
        campo('alta-rut', 'RUT', a.rut, 'text', 'placeholder="12.345.678-5"') +
        campo('alta-email', 'Correo', a.email, 'email', 'autocomplete="email" placeholder="tu@correo.cl"') +
        '<button type="button" class="btn btn-azul" data-accion="crear-cuenta"' + (E.cargando ? ' disabled' : '') + '>' +
        (E.cargando ? '<span class="girador"></span>' : 'Crear cuenta') + '</button>' +
        '<button type="button" class="btn-texto" data-accion="ir-ingreso">Ya tengo cuenta</button>' +
        '</div>' +
        '<p class="pie">Estacionamiento y monedero · ParksurPlus</p>' +
        '</div>';
    }

    var lista = E.patentes.length
      ? E.patentes.map(function (p) {
        return '<div class="patente"><span class="letras">' + esc(p.patente) + '</span>' +
          '<span class="tipo">' + esc(p.tipo || 'auto') + '</span></div>';
      }).join('')
      : '<p class="suave">Todavía no tienes ninguna patente guardada.</p>';

    return '<div class="login">' +
      '<div class="marca"><span class="cuadro">P+</span>' +
      '<span class="nombre">ParksurPlus<small>Conductor</small></span></div>' +
      '<p class="bajada">Crear cuenta · paso 2 de 2</p>' +
      '<div class="card">' + pasosAlta() + avisos() +
      '<p>Cuenta creada. Ahora agrega tu patente: se escribe como quieras, la app la deja en mayúsculas y sin guiones.</p>' +
      lista +
      campo('alta-patente', 'Patente', a.patente, 'text', 'autocapitalize="characters" spellcheck="false" placeholder="AB-CD-12"') +
      '<button type="button" class="btn btn-verde" data-accion="guardar-patente-alta"' + (E.cargando ? ' disabled' : '') + '>' +
      (E.cargando ? '<span class="girador"></span>' : 'Guardar patente') + '</button>' +
      '<button type="button" class="btn btn-borde" data-accion="ir-inicio">Ir a mi cuenta</button>' +
      '</div>' +
      '<p class="pie">Estacionamiento y monedero · ParksurPlus</p>' +
      '</div>';
  }

  function vistaInicio() {
    var patentes = E.patentes.length
      ? E.patentes.map(function (p) {
        return '<div class="patente"><span class="letras">' + esc(p.patente) + '</span>' +
          '<span class="tipo">' + esc(p.tipo || 'auto') + '</span></div>';
      }).join('')
      : '<p class="suave">No tienes patentes guardadas. Agrega la primera abajo.</p>';

    var montos = E.montos.length
      ? '<div class="montos">' + E.montos.map(function (m) {
        return '<button type="button" class="monto-chip' + (E.montoElegido === m ? ' activo' : '') +
          '" data-accion="elegir-monto" data-monto="' + esc(m) + '">' + esc(pesos(m)) + '</button>';
      }).join('') + '</div>'
      : '<p class="suave">Los montos se están pidiendo al servidor...</p>';

    var medios = '<label class="campo"><span>Medio de pago</span><select id="medio">' +
      MEDIOS.map(function (m) {
        return '<option value="' + esc(m) + '"' + (E.medio === m ? ' selected' : '') + '>' + esc(m) + '</option>';
      }).join('') + '</select></label>';

    var recarga = '';
    if (E.recarga) {
      var r = E.recarga;
      recarga = '<div class="card-ok"><h2>Recarga confirmada</h2>' +
        '<p>Folio ' + esc(r.folio) + ' · ' + esc(pesos(r.monto)) + '</p>' +
        '<div class="fila-dato"><div class="et">Saldo</div><div class="va">' + esc(pesos(r.saldo)) + '</div></div>' +
        (r.atrasos_pagados > 0
          ? '<div class="fila-dato"><div class="et">Pagos atrasados</div><div class="va">' +
            esc(r.atrasos_pagados) + ' saldados por ' + esc(pesos(r.atrasos_monto)) + '</div></div>'
          : '') +
        '<p style="margin-top:10px">Enviamos el comprobante a ' + esc(E.email || 'tu correo') + '.</p>' +
        '</div>';
    }

    return '<div class="pantalla">' +
      encabezado('Mi cuenta', E.nombre + (E.cuenta ? ' · ' + E.cuenta : '')) +
      '<div class="cuerpo">' + avisos() + recarga +
      '<div class="card"><h2>Saldo</h2>' +
      '<div class="saldo"><span class="monto">' + esc(pesos(E.saldo)) + '</span><span class="moneda">CLP</span></div>' +
      '<p class="pista">' + esc(E.estado || '') + '</p></div>' +
      '<div class="card"><h2>Mis patentes</h2>' + patentes +
      '<div class="fila" style="margin-top:10px">' +
      campo('patente-nueva', 'Agregar otra patente', E.patenteNueva, 'text', 'autocapitalize="characters" spellcheck="false" placeholder="AB-CD-12"') +
      '<button type="button" class="btn btn-borde" style="width:120px;height:52px" data-accion="guardar-patente"' + (E.cargando ? ' disabled' : '') + '>Guardar</button>' +
      '</div></div>' +
      '<div class="card"><h2>Recargar saldo</h2>' +
      '<p>Elige un monto. Los botones son los que ofrece la plataforma.</p>' + montos + medios +
      '<button type="button" class="btn btn-naranja" data-accion="recargar"' + (E.cargando || !E.montoElegido ? ' disabled' : '') + '>' +
      (E.cargando ? '<span class="girador"></span>' : 'Recargar ' + (E.montoElegido ? pesos(E.montoElegido) : '')) + '</button>' +
      '<p class="pista">Al recargar te llega el comprobante por correo. El saldo también salda tus pagos atrasados.</p>' +
      '</div>' +
      '</div></div>';
  }

  function render() {
    var raiz = document.getElementById('pantalla');
    var foco = document.activeElement && document.activeElement.id;
    var html = '';

    if (E.pantalla === 'ingreso') html = vistaIngreso();
    else if (E.pantalla === 'alta') html = vistaAlta();
    else html = vistaInicio();

    raiz.innerHTML = html;

    if (foco) {
      var nuevo = document.getElementById(foco);
      if (nuevo) {
        try {
          nuevo.focus();
          if (typeof nuevo.setSelectionRange === 'function' && nuevo.type === 'text') {
            nuevo.setSelectionRange(nuevo.value.length, nuevo.value.length);
          }
        } catch (e) { /* el campo no admite seleccion */ }
      }
    }
  }

  // ---------------------------------------------------------- acciones

  function fallar(e) {
    E.cargando = false;
    if (e && e.red) E.avisoRed = e.mensaje;
    else E.error = (e && e.mensaje) || 'La API no pudo completar la operacion.';
    render();
  }

  function limpiarAvisos() {
    E.error = null;
    E.avisoRed = null;
    E.exito = null;
  }

  function cargarCuenta() {
    if (!E.sesion) return;
    var token = E.sesion.token;

    Promise.all([
      api.monedero(token),
      api.patentes(token),
      api.montos(token)
    ]).then(function (res) {
      var monedero = res[0] || {};
      var patentes = res[1] || {};
      var montos = res[2] || {};

      E.nombre = monedero.nombre || '';
      E.saldo = Number(monedero.saldo) || 0;
      E.estado = monedero.estado || '';
      E.patentes = patentes.patentes || [];
      E.montos = montos.montos || [];
      E.minimo = Number(montos.minimo) || 0;
      E.maximo = Number(montos.maximo) || 0;

      if (!E.montoElegido && E.montos.length) E.montoElegido = E.montos[0];
      render();

      // El correo del conductor: la ficha se pide por patente o por RUT, asi
      // que se usa la primera patente. Sin patentes no hay comprobante que
      // anunciar y la pantalla lo dice en genérico.
      var primera = E.patentes.length ? E.patentes[0].patente : '';
      if (!primera) return null;

      return api.ficha(token, primera).then(function (ficha) {
        E.email = (ficha && ficha.email) || '';
        render();
      }).catch(function () { return null; });
    }).catch(function (e) {
      if (e && e.red) E.avisoRed = e.mensaje; else E.error = e.mensaje;
      render();
    });
  }

  function ingresar() {
    var cuenta = (document.getElementById('cuenta').value || '').trim();
    var clave = (document.getElementById('clave').value || '').trim();

    if (!cuenta || !clave) {
      E.error = 'Escribe la cuenta y la clave.';
      render();
      return;
    }

    E.cargando = true;
    limpiarAvisos();
    render();

    var intentos = [clave].concat(CLAVES.filter(function (c) { return c !== clave; }));

    (function probar(indice) {
      if (indice >= intentos.length) {
        E.cargando = false;
        E.error = 'La cuenta o la clave no coinciden.';
        render();
        return;
      }
      api.ingreso(cuenta, intentos[indice]).then(function (data) {
        if (!data || !data.access_token) {
          throw new ErrorApi('SIN_TOKEN', 'La API no devolvió un token.', 500);
        }
        E.sesion = { token: data.access_token, sujetoId: data.sujeto_id || '' };
        guardar({ token: E.sesion.token, sujeto_id: E.sesion.sujetoId, cuenta: cuenta });
        E.cargando = false;
        E.cuenta = cuenta;
        E.pantalla = 'inicio';
        limpiarAvisos();
        render();
        cargarCuenta();
      }).catch(function (e) {
        if (e && e.red) { fallar(e); return; }
        if (e && e.codigo === 'CREDENCIALES_INVALIDAS' && indice + 1 < intentos.length) {
          probar(indice + 1);
          return;
        }
        fallar(e);
      });
    })(0);
  }

  function crearCuenta() {
    var nombre = (document.getElementById('alta-nombre').value || '').trim();
    var rut = (document.getElementById('alta-rut').value || '').trim();
    var email = (document.getElementById('alta-email').value || '').trim();

    E.alta.nombre = nombre;
    E.alta.rut = rut;
    E.alta.email = email;

    if (!nombre) {
      E.error = 'Escribe tu nombre.';
      render();
      return;
    }

    E.cargando = true;
    limpiarAvisos();
    render();

    // Paso 1: la cuenta, sin patente.
    api.registro({ nombre: nombre, rut: rut, email: email }).then(function (data) {
      E.cargando = false;
      E.sesion = { token: data.access_token, sujetoId: data.id || '' };
      E.cuenta = data.id || '';
      guardar({ token: E.sesion.token, sujeto_id: E.sesion.sujetoId, cuenta: E.cuenta });
      E.pasoAlta = 2;
      E.patentes = [];
      limpiarAvisos();
      E.exito = 'Cuenta creada. Ahora agrega tu patente.';
      render();
      cargarCuenta();
    }).catch(fallar);
  }

  function guardarPatenteEnAlta() {
    var campo = document.getElementById('alta-patente');
    var patente = normalizarPatente(campo ? campo.value : E.alta.patente);
    E.alta.patente = patente;

    if (!patente) {
      E.error = 'Escribe la patente.';
      render();
      return;
    }

    E.cargando = true;
    limpiarAvisos();
    render();

    api.guardarPatente(E.sesion.token, patente).then(function () {
      E.cargando = false;
      E.alta.patente = '';
      E.exito = 'Patente ' + patente + ' guardada.';
      render();
      cargarCuenta();
    }).catch(fallar);
  }

  function guardarPatente() {
    var campo = document.getElementById('patente-nueva');
    var patente = normalizarPatente(campo ? campo.value : E.patenteNueva);
    E.patenteNueva = patente;

    if (!patente) {
      E.error = 'Escribe la patente que quieres guardar.';
      render();
      return;
    }

    E.cargando = true;
    limpiarAvisos();
    render();

    api.guardarPatente(E.sesion.token, patente).then(function (data) {
      E.cargando = false;
      E.patenteNueva = '';
      E.exito = 'Patente ' + (data.patente || patente) + ' guardada.';
      render();
      cargarCuenta();
    }).catch(fallar);
  }

  function recargar() {
    if (!E.sesion || !E.montoElegido) return;

    var medio = document.getElementById('medio');
    if (medio && medio.value) E.medio = medio.value;

    E.cargando = true;
    limpiarAvisos();
    render();

    api.recargar(E.sesion.token, E.montoElegido, E.medio, nuevaClave()).then(function (data) {
      E.cargando = false;
      E.recarga = data;
      E.saldo = Number(data.saldo) || E.saldo;
      E.exito = 'Recarga confirmada.';
      render();
      cargarCuenta();
    }).catch(fallar);
  }

  function salir() {
    var token = E.sesion && E.sesion.token;
    if (token) api.salir(token).catch(function () { /* el token se descarta igual */ });

    var g = guardado();
    delete g.token;
    delete g.sujeto_id;
    delete g.cuenta;
    escribir(g);

    E = estadoInicial();
    E.claveEscrita = CLAVE_DEMO;
    render();
  }

  // ------------------------------------------------------------ eventos

  var ACCIONES = {
    'ingresar': ingresar,
    'salir': salir,
    'ir-alta': function () {
      E.pantalla = 'alta';
      E.pasoAlta = 1;
      limpiarAvisos();
      render();
    },
    'ir-ingreso': function () {
      E.pantalla = 'ingreso';
      E.sesion = null;
      limpiarAvisos();
      render();
    },
    'ir-inicio': function () {
      E.pantalla = 'inicio';
      limpiarAvisos();
      render();
      cargarCuenta();
    },
    'crear-cuenta': crearCuenta,
    'guardar-patente-alta': guardarPatenteEnAlta,
    'guardar-patente': guardarPatente,
    'elegir-monto': function (boton) {
      E.montoElegido = Number(boton.getAttribute('data-monto')) || null;
      render();
    },
    'recargar': recargar
  };

  document.getElementById('pantalla').addEventListener('click', function (ev) {
    var boton = ev.target.closest('[data-accion]');
    if (!boton || boton.disabled) return;
    var accion = ACCIONES[boton.getAttribute('data-accion')];
    if (accion) accion(boton);
  });

  document.getElementById('pantalla').addEventListener('input', function (ev) {
    var entrada = ev.target;
    if (!entrada || !entrada.id) return;

    if (entrada.id === 'cuenta') E.cuenta = entrada.value;
    else if (entrada.id === 'clave') E.claveEscrita = entrada.value;
    else if (entrada.id === 'alta-nombre') E.alta.nombre = entrada.value;
    else if (entrada.id === 'alta-rut') E.alta.rut = entrada.value;
    else if (entrada.id === 'alta-email') E.alta.email = entrada.value;
    else if (entrada.id === 'alta-patente') E.alta.patente = entrada.value;
    else if (entrada.id === 'patente-nueva') E.patenteNueva = entrada.value;
  });

  document.getElementById('pantalla').addEventListener('change', function (ev) {
    if (ev.target && ev.target.id === 'medio') {
      E.medio = ev.target.value;
    }
  });

  document.getElementById('pantalla').addEventListener('keydown', function (ev) {
    if (ev.key !== 'Enter' || E.cargando) return;
    var id = ev.target && ev.target.id;

    if (id === 'cuenta' || id === 'clave') {
      ev.preventDefault();
      ingresar();
    } else if (id === 'alta-nombre' || id === 'alta-rut' || id === 'alta-email') {
      ev.preventDefault();
      crearCuenta();
    } else if (id === 'alta-patente') {
      ev.preventDefault();
      guardarPatenteEnAlta();
    } else if (id === 'patente-nueva') {
      ev.preventDefault();
      guardarPatente();
    }
  });

  // ------------------------------------------------------------- arranque

  function iniciar() {
    var g = guardado();
    E.claveEscrita = CLAVE_DEMO;

    if (g.token) {
      E.sesion = { token: g.token, sujetoId: g.sujeto_id || '' };
      E.cuenta = g.cuenta || CUENTA_DEMO;
      E.pantalla = 'inicio';
      render();
      cargarCuenta();
      return;
    }

    E.cuenta = CUENTA_DEMO;
    render();
  }

  iniciar();
})();
