/*
 * ParkSur+ Verificador: la maqueta web de la fiscalización.
 *
 * Es la misma app del APK, en el navegador: mismas pantallas, mismos textos,
 * las mismas rutas de la API y las mismas reglas.
 *
 * La app tiene dos roles sobre la misma cuenta de municipalidad:
 *
 *  - **Verificador**: lee la patente, ve dónde está el vehículo (zona y
 *    dirección) y deja la lectura registrada. No sanciona.
 *  - **Fiscalizador**: revisa las lecturas que dejaron los verificadores de su
 *    municipalidad y, si corresponde, levanta la infracción con foto.
 *
 * La verificación se registra sola: al consultar, la lectura queda escrita con
 * una clave de idempotencia derivada de la patente, la zona y el minuto, así
 * que un reintento no la duplica. La infracción viaja georreferenciada: con el
 * GPS del teléfono si está disponible, y si no con las coordenadas de la zona.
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
  var ALMACEN = 'parksur_verificador_demo';
  var FOTO_LADO_MAXIMO = 1024;
  // El mismo presupuesto que la app Android: 10 KB de JPEG. CloudFront
  // rechazaba con 403 los cuerpos de mas de 8 KB (SizeRestrictions_BODY del
  // WAF); esa regla quedo en `count` en aws/cdn.tf, asi que la foto viaja
  // entera. Si alguna vez se vuelve a bloquear, hay que bajar este numero.
  var FOTO_PRESUPUESTO = 10 * 1024;
  var FOTO_ESCALA_MINIMA = 0.12;

  // Las cuentas de la demo, para entrar con un clic. Se pueden cambiar, como
  // en la app: son las mismas que existen en la base de la demo.
  var CUENTAS_DEMO = {
    verificador: 'v.paz',
    fiscalizador: 'c.rojas'
  };

  function estadoInicial() {
    return {
      pantalla: 'login',
      cargando: false,
      sesion: null,
      rol: 'verificador',
      cuenta: '',
      claveEscrita: '',
      avisoRed: null,
      error: null,
      exito: null,
      zonas: [],
      zonaElegida: null,
      patente: '',
      consulta: null,
      lectura: null,
      lecturaId: null,
      lecturas: [],
      filtroBandeja: 'sin-revisar',
      motivos: [],
      motivoElegido: null,
      zonaInfraccion: null,
      gps: null,
      foto: null,
      fotoCargando: false,
      infracciones: [],
      historial: [],
      notaCreada: null
    };
  }

  var E = estadoInicial();
  var claveInfraccion = nuevaClave();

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

  function textoODefecto(valor, porDefecto) {
    if (valor === null || valor === undefined) return porDefecto;
    var s = String(valor);
    return s === '' || s === 'null' ? porDefecto : s;
  }

  function pesos(monto) {
    var n = Number(monto) || 0;
    return n > 0 ? '$ ' + n.toLocaleString('es-CL') : 'Sin monto';
  }

  function esFiscalizador() {
    return E.rol === 'fiscalizador';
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
    E.rol = 'verificador';
    E.cuenta = CUENTAS_DEMO.verificador;
    E.pantalla = 'login';
    E.cargando = false;
    E.consulta = null;
    E.lectura = null;
    E.lecturas = [];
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
    ingreso: function (cuenta, clave, tipo) {
      return pedir('POST', '/auth/login', { cuerpo: { tipo: tipo, cuenta: cuenta, clave: clave } });
    },
    salir: function (token) {
      return pedir('POST', '/auth/logout', { token: token, cuerpo: {} });
    },
    zonas: function (token) {
      return pedir('GET', '/zonas', { token: token });
    },
    consultar: function (token, patente, zona) {
      var ruta = '/fiscalizacion/consultar?patente=' + encodeURIComponent(patente);
      if (zona) ruta += '&zona=' + encodeURIComponent(zona);
      return pedir('GET', ruta, { token: token });
    },
    lectura: function (token, patente, zona, clave) {
      var cuerpo = { patente: patente, proveedor: 'ParkSur Verificador web' };
      if (zona) cuerpo.zona = zona;
      return pedir('POST', '/fiscalizacion/lecturas', { token: token, cuerpo: cuerpo, clave: clave });
    },
    bandeja: function (token, filtros) {
      var partes = [];
      if (filtros && filtros.revisada !== undefined && filtros.revisada !== null) {
        partes.push('revisada=' + (filtros.revisada ? '1' : '0'));
      }
      if (filtros && filtros.zona) partes.push('zona=' + encodeURIComponent(filtros.zona));
      partes.push('limite=' + ((filtros && filtros.limite) || 50));
      return pedir('GET', '/fiscalizacion/lecturas?' + partes.join('&'), { token: token });
    },
    revisar: function (token, id) {
      return pedir('POST', '/fiscalizacion/lecturas/' + encodeURIComponent(id) + '/revisar', { token: token, cuerpo: {} });
    },
    motivos: function (token) {
      return pedir('GET', '/fiscalizacion/motivos', { token: token });
    },
    historial: function (token, patente) {
      return pedir('GET', '/fiscalizacion/patentes/' + encodeURIComponent(patente) + '/historial', { token: token });
    },
    infracciones: function (token) {
      return pedir('GET', '/fiscalizacion/infracciones', { token: token });
    },
    levantar: function (token, datos, clave) {
      return pedir('POST', '/fiscalizacion/infracciones', {
        token: token,
        cuerpo: datos,
        clave: clave,
        espera: 120000
      });
    }
  };

  // ------------------------------------------------------------ patente

  /** Mayusculas y solo letras y digitos: se van guiones, espacios y acentos. */
  function normalizarPatente(texto) {
    return String(texto || '')
      .toUpperCase()
      .split('')
      .filter(function (c) { return /[A-Z0-9]/.test(c); })
      .join('');
  }

  /**
   * La clave de idempotencia de la verificación automática.
   *
   * Sale de la patente ya normalizada, la zona y el minuto: consultar dos
   * veces la misma patente en la misma zona y el mismo minuto no deja dos
   * lecturas, y una consulta en otra zona o al minuto siguiente sí queda
   * registrada aparte.
   */
  function claveDeLectura(patente, zona) {
    var minuto = Math.floor(Date.now() / 60000);
    return 'lec-' + normalizarPatente(patente) + '-' + (zona || 'sin-zona') + '-' + minuto;
  }

  /** La API no manda la hora: va escrita dentro del detalle. */
  function horaDelDetalle(detalle) {
    var m = /\b(\d{1,2}:\d{2})\b/.exec(String(detalle || ''));
    return m ? m[1] : null;
  }

  var ESTADOS = {
    'PAGANDO': { titulo: 'PAGANDO', clase: 'est-pagando' },
    'NO PAGANDO': { titulo: 'NO PAGANDO', clase: 'est-no-pagando' },
    'VENCIDA': { titulo: 'VENCIDA', clase: 'est-vencida' },
    'LIBERADA DE PAGO': { titulo: 'LIBERADA DE PAGO', clase: 'est-liberada' },
    'PAGADA EN OTRA ZONA': { titulo: 'PAGADA EN OTRA ZONA', clase: 'est-otra-zona' },
    'DESCONOCIDA': { titulo: 'PATENTE DESCONOCIDA', clase: 'est-desconocida' }
  };

  function estadoDe(resultado) {
    return ESTADOS[String(resultado || '').trim().toUpperCase()] || ESTADOS.DESCONOCIDA;
  }

  /** La fecha de la nota viene como d-m-Y; la de hoy se compara con la del equipo. */
  function esDeHoy(fecha) {
    var m = /^(\d{1,2})-(\d{1,2})-(\d{4})$/.exec(String(fecha || '').trim());
    if (!m) return false;
    var hoy = new Date();
    return Number(m[1]) === hoy.getDate() &&
      Number(m[2]) === hoy.getMonth() + 1 &&
      Number(m[3]) === hoy.getFullYear();
  }

  // --------------------------------------------------------------- foto

  /**
   * La evidencia se achica antes de mandarla: JPEG, lado maximo de 1024 px y
   * un presupuesto de bytes, bajando la calidad y despues la escala.
   */
  function comprimirFoto(archivo) {
    return new Promise(function (resolver, rechazar) {
      var lector = new FileReader();
      lector.onerror = function () { rechazar(new Error('No se pudo leer la foto. Tómala de nuevo.')); };
      lector.onload = function () {
        var imagen = new Image();
        imagen.onerror = function () { rechazar(new Error('No se pudo leer la foto. Tómala de nuevo.')); };
        imagen.onload = function () {
          var escala = Math.min(1, FOTO_LADO_MAXIMO / Math.max(imagen.width, imagen.height));
          var calidad = 75;
          var ultima = null;

          for (var intento = 0; intento < 80; intento++) {
            var ancho = Math.max(1, Math.round(imagen.width * escala));
            var alto = Math.max(1, Math.round(imagen.height * escala));
            var lienzo = document.createElement('canvas');
            lienzo.width = ancho;
            lienzo.height = alto;
            lienzo.getContext('2d').drawImage(imagen, 0, 0, ancho, alto);
            var url = lienzo.toDataURL('image/jpeg', calidad / 100);
            var base64 = url.slice(url.indexOf(',') + 1);
            ultima = { base64: base64, url: url, bytes: Math.round(base64.length * 0.75) };
            if (ultima.bytes <= FOTO_PRESUPUESTO) break;
            if (calidad > 40) {
              calidad = Math.max(40, calidad - 15);
            } else if (escala > FOTO_ESCALA_MINIMA) {
              escala = Math.max(FOTO_ESCALA_MINIMA, escala * 0.7);
            } else {
              break;
            }
          }

          if (ultima.bytes > FOTO_PRESUPUESTO) {
            rechazar(new Error('La foto es demasiado pesada para enviarse. Tómala de nuevo.'));
            return;
          }

          resolver(ultima);
        };
        imagen.src = lector.result;
      };
      lector.readAsDataURL(archivo);
    });
  }

  // --------------------------------------------------------- las vistas

  function avisos(conReintento) {
    var html = '';
    if (E.avisoRed) {
      html += '<div class="aviso aviso-red" role="alert"><h3>Sin comunicación con la API</h3>' +
        '<div>' + esc(E.avisoRed) + '</div>' +
        (conReintento ? '<button type="button" data-accion="consultar">Reintentar</button>' : '') +
        '</div>';
    }
    if (E.error) {
      html += '<div class="aviso aviso-error" role="alert">' + esc(E.error) + '</div>';
    }
    if (E.exito) {
      html += '<div class="aviso aviso-ok" role="status">' + esc(E.exito) + '</div>';
    }
    return html;
  }

  function encabezado(titulo, subtitulo, accionSalir) {
    return '<div class="encabezado"><div><h1>' + esc(titulo) + '</h1>' +
      '<p class="sub">' + esc(subtitulo) + '</p></div>' +
      '<button type="button" class="btn-salir" data-accion="' + accionSalir + '">Salir</button></div>' +
      (E.cargando ? '<div class="barra-carga"></div>' : '');
  }

  function chipsZona(accion, elegida, incluirTodas) {
    var html = '<div class="chips">';
    if (incluirTodas) {
      html += '<button type="button" class="chip' + (elegida === null ? ' activo' : '') +
        '" data-accion="' + accion + '" data-zona="">Todas las zonas</button>';
    }
    E.zonas.forEach(function (z) {
      html += '<button type="button" class="chip' + (elegida === z.id ? ' activo' : '') +
        '" data-accion="' + accion + '" data-zona="' + esc(z.id) + '">' +
        esc(z.id + ' ' + z.nombre) + '</button>';
    });
    return html + '</div><div class="pie-chips">Desliza para ver más zonas  ›</div>';
  }

  function filaDato(etiqueta, valor, destacado) {
    return '<div class="fila-dato' + (destacado ? ' destacado' : '') + '"><div class="et">' +
      esc(etiqueta) + '</div><div class="va">' + esc(valor) + '</div></div>';
  }

  function barraNavegacion(activa) {
    var pestanas = [
      { id: 'consulta', texto: 'Consultar' },
      { id: 'bandeja', texto: esFiscalizador() ? 'Revisar' : 'Mis lecturas' }
    ];
    if (esFiscalizador()) pestanas.push({ id: 'listado', texto: 'Infracciones' });
    pestanas.push({ id: 'historial', texto: 'Historial' });

    return '<div class="barra-nav">' + pestanas.map(function (p) {
      return '<button type="button" class="' + (activa === p.id ? 'activo' : '') +
        '" data-accion="navegar" data-pantalla="' + p.id + '">' +
        '<span class="marca-tab"></span>' + esc(p.texto) + '</button>';
    }).join('') + '</div>';
  }

  function vistaLogin() {
    var roles = [
      { id: 'verificador', titulo: 'Verificador', texto: 'Lee la patente y deja el estado listo.' },
      { id: 'fiscalizador', titulo: 'Fiscalizador', texto: 'Revisa lo que dejó el verificador y sanciona.' }
    ];

    return '<div class="login">' +
      '<div class="marca"><span class="cuadro">P+</span>' +
      '<span class="nombre">ParkSur+<small>Verificador</small></span></div>' +
      '<p class="bajada">Fiscalización en calle</p>' +
      '<div class="card">' +
      '<h2>¿Con qué rol entras?</h2>' +
      '<div class="roles">' + roles.map(function (r) {
        return '<button type="button" class="rol' + (E.rol === r.id ? ' activo' : '') +
          '" data-accion="elegir-rol" data-rol="' + r.id + '">' +
          '<span class="titulo">' + esc(r.titulo) + '</span>' +
          '<span class="texto">' + esc(r.texto) + '</span></button>';
      }).join('') + '</div>' +
      avisos(false) +
      '<label class="campo"><span>Cuenta</span>' +
      '<input id="cuenta" type="text" autocomplete="username" autocapitalize="none" spellcheck="false" placeholder="' +
      esc(CUENTAS_DEMO[E.rol]) + '" value="' + esc(E.cuenta) + '"></label>' +
      '<label class="campo"><span>Clave</span>' +
      '<input id="clave" type="password" autocomplete="current-password" value="' + esc(E.claveEscrita) + '"></label>' +
      '<button type="button" class="btn btn-azul" data-accion="ingresar"' + (E.cargando ? ' disabled' : '') + '>' +
      (E.cargando ? '<span class="girador"></span>' : 'Ingresar como ' + (E.rol === 'fiscalizador' ? 'fiscalizador' : 'verificador')) + '</button>' +
      '<p class="pista">Las credenciales de la demo ya están escritas. La clave es la de la API de la demo; se puede cambiar.</p>' +
      '</div>' +
      '<p class="pie">Fiscalización y lectura de matrículas · ParkSur+</p>' +
      '</div>';
  }

  function vistaJornada() {
    var zonas = E.zonas.length
      ? E.zonas.map(function (z) { return z.id + ' ' + z.nombre; }).join(' · ')
      : 'Las zonas se están cargando...';

    return '<div class="pantalla">' +
      encabezado('Inicio de jornada', E.cuenta + ' · ' + (esFiscalizador() ? 'Fiscalizador' : 'Verificador'), 'salir') +
      '<div class="cuerpo">' + avisos(false) +
      '<div class="card"><h2>Jornada de ' + esc(E.cuenta) + '</h2>' +
      '<p>' + (esFiscalizador()
        ? 'Revisas las lecturas que dejaron los verificadores de tu municipalidad y levantas la infracción cuando corresponde.'
        : 'Lees las patentes y dejas la verificación registrada para que el fiscalizador la revise.') + '</p>' +
      filaDato('Zonas', zonas) +
      '<p class="pista">La app ya no registra el equipo: la jornada queda con tu cuenta.</p>' +
      '</div>' +
      '<div class="card"><button type="button" class="btn btn-naranja" data-accion="comenzar-jornada">Comenzar jornada</button>' +
      '<button type="button" class="btn btn-borde" data-accion="salir">Cerrar sesión</button></div>' +
      '</div></div>';
  }

  function tarjetaUbicacion(c) {
    var u = c.ubicacion;
    if (!u) {
      return '<div class="card"><h2>Dónde está el vehículo</h2>' +
        '<p class="suave">La plataforma no tiene una zona para esta patente: no hay estadía ni pago vigente, y la consulta no se hizo en una zona.</p></div>';
    }

    return '<div class="card"><h2>Dónde está el vehículo</h2>' +
      filaDato('Zona', textoODefecto(u.zona, '-') + (u.nombre ? ' · ' + u.nombre : ''), true) +
      filaDato('Dirección', textoODefecto(u.direccion, 'Sin dirección registrada'), true) +
      filaDato('Comuna', textoODefecto(u.comuna, '-')) +
      (u.lat !== null && u.lat !== undefined
        ? filaDato('Coordenadas', Number(u.lat).toFixed(4) + ', ' + Number(u.lng).toFixed(4))
        : '') +
      '</div>';
  }

  function vistaConsulta() {
    var c = E.consulta;
    var zonas = E.zonas.length
      ? chipsZona('elegir-zona', E.zonaElegida, true)
      : '<p class="suave">Las zonas no se han cargado todavía.</p>';

    var resultado = '';
    if (c) {
      var est = estadoDe(c.resultado);
      var hora = horaDelDetalle(c.detalle);
      resultado = '<div class="card">' +
        '<div class="cabecera-resultado">' +
        '<span class="patente">' + esc(c.patente) + '</span>' +
        (E.zonaElegida ? '<span class="pastilla zona">' + esc(E.zonaElegida) + '</span>' : '') +
        '</div>' +
        '<div class="etiqueta-estado ' + est.clase + '">' + esc(est.titulo) + '</div>' +
        '<p class="suave" style="margin:10px 0">' + esc(c.detalle) + '</p>' +
        (hora ? filaDato('Vence a las', hora, true) : '') +
        filaDato('Estadía', textoODefecto(c.estadia_id, '-')) +
        filaDato('Conductor', textoODefecto(c.conductor_id, '-')) +
        '</div>' +
        tarjetaUbicacion(c) +
        '<div class="card"><h2>Verificación automática</h2>' +
        (E.lectura
          ? '<p style="color:var(--verde);font-weight:600">Lectura registrada: ' + esc(E.lectura.resultado) + '</p>' +
            (esFiscalizador()
              ? '<p class="suave">Queda en la bandeja para revisar. Si la patente no está pagando, puedes levantar la infracción.</p>'
              : '<p class="suave">Queda lista para que el fiscalizador la revise.</p>')
          : '<p class="suave">La lectura se registra sola al consultar, con la patente, la zona y el minuto.</p>') +
        (esFiscalizador()
          ? '<button type="button" class="btn btn-borde naranja" data-accion="abrir-infraccion"' + (E.cargando ? ' disabled' : '') + '>Levantar infracción con foto</button>'
          : '') +
        '<button type="button" class="btn btn-borde azul" data-accion="historial">Ver historial de la patente</button>' +
        '</div>';
    } else {
      resultado = '<div class="card vacio"><h2>Sin consulta</h2>' +
        '<p>Escribe la patente y aprieta Consultar. La pantalla nunca se queda en blanco: ' +
        'si la API no contesta, sale el aviso arriba.</p></div>';
    }

    return '<div class="pantalla">' +
      encabezado('Consultar patente', E.cuenta + ' · ' + (esFiscalizador() ? 'Fiscalizador' : 'Verificador'), 'salir') +
      '<div class="cuerpo">' + avisos(true) +
      '<div class="card"><h2>Patente del vehículo</h2>' +
      '<div class="fila">' +
      '<label class="campo"><span>Patente</span>' +
      '<input id="patente" type="text" autocapitalize="characters" autocomplete="off" spellcheck="false" placeholder="ABCD12" value="' + esc(E.patente) + '"></label>' +
      '<button type="button" class="btn btn-azul btn-consultar" data-accion="consultar"' + (E.cargando ? ' disabled' : '') + '>' +
      (E.cargando ? '<span class="girador"></span>' : 'Consultar') + '</button>' +
      '</div>' +
      '<p class="pista">Se escribe como quieras: la app la deja en mayúsculas y sin guiones.</p>' +
      '<h2 style="margin:14px 0 6px">Zona donde se verifica</h2>' + zonas +
      '</div>' + resultado +
      '</div>' + barraNavegacion('consulta') + '</div>';
  }

  function vistaBandeja() {
    var filtros = '<div class="chips">' +
      '<button type="button" class="chip' + (E.filtroBandeja === 'sin-revisar' ? ' activo' : '') +
      '" data-accion="filtro-bandeja" data-filtro="sin-revisar">Sin revisar</button>' +
      '<button type="button" class="chip' + (E.filtroBandeja === 'todas' ? ' activo' : '') +
      '" data-accion="filtro-bandeja" data-filtro="todas">Todas</button>' +
      '</div>';

    var filas = E.lecturas.length
      ? E.lecturas.map(function (l) {
        var est = estadoDe(l.resultado);
        var revisada = !!l.revisada;
        return '<div class="nota">' +
          '<div class="cabecera"><span class="patente">' + esc(l.patente) + '</span>' +
          (l.zona ? '<span class="pastilla zona">' + esc(l.zona) + '</span>' : '') +
          '<span class="pastilla ' + (revisada ? 'verde' : 'rojo') + '">' + (revisada ? 'Revisada' : 'Sin revisar') + '</span></div>' +
          '<div class="etiqueta-estado ' + est.clase + '" style="font-size:16px;padding:8px 12px">' + esc(est.titulo) + '</div>' +
          '<p class="fecha">' + esc(textoODefecto(l.fecha, '-')) + ' · ' + esc(textoODefecto(l.fiscalizador, l.fiscalizador_id || '-')) + '</p>' +
          filaDato('Zona', textoODefecto(l.zona_nombre, textoODefecto(l.zona, '-'))) +
          filaDato('Dirección', textoODefecto(l.zona_direccion, 'Sin dirección registrada')) +
          filaDato('Lectura', '#' + esc(l.id)) +
          (revisada
            ? filaDato('Revisada por', textoODefecto(l.revisada_por, '-') + ' · ' + textoODefecto(l.revisada_at, '')) +
              (l.infraccion_id ? filaDato('Infracción', '#' + esc(l.infraccion_id)) : '')
            : '') +
          (esFiscalizador() && !revisada
            ? '<div style="margin-top:10px">' +
              '<button type="button" class="btn btn-borde" data-accion="revisar-lectura" data-id="' + esc(l.id) + '">Marcar como revisada</button>' +
              '<button type="button" class="btn btn-naranja" data-accion="infraccion-desde-lectura" data-id="' + esc(l.id) + '">Levantar infracción</button>' +
              '</div>'
            : '') +
          '</div>';
      }).join('')
      : '<div class="card vacio"><h2>No hay lecturas para revisar</h2>' +
        '<p>' + (esFiscalizador()
          ? 'Las que dejen los verificadores de tu municipalidad aparecen aquí.'
          : 'Las que registres al consultar aparecen aquí.') + '</p></div>';

    return '<div class="pantalla">' +
      encabezado(esFiscalizador() ? 'Revisar lecturas' : 'Mis lecturas',
        E.cuenta + ' · ' + E.lecturas.length + ' en la lista', 'salir') +
      '<div class="cuerpo">' + avisos(false) +
      '<div class="card"><h2>Qué miro</h2>' + filtros +
      '<p class="pista">' + (esFiscalizador()
        ? 'Ves las lecturas de los fiscalizadores y verificadores de tu municipalidad.'
        : 'Solo ves las tuyas: la revisión es del fiscalizador.') + '</p></div>' +
      filas +
      '</div>' + barraNavegacion('bandeja') + '</div>';
  }

  function tarjetaGps() {
    var g = E.gps;

    if (g && g.estado === 'listo') {
      return '<div class="card"><h2>Dónde se levanta la infracción</h2>' +
        '<p>Ubicación del teléfono: ±' + esc(g.precision) + ' m.</p>' +
        filaDato('Coordenadas', g.lat.toFixed(5) + ', ' + g.lng.toFixed(5), true) +
        '<button type="button" class="btn btn-borde" data-accion="pedir-gps">Actualizar la ubicación</button></div>';
    }

    if (g && g.estado === 'pidiendo') {
      return '<div class="card"><h2>Dónde se levanta la infracción</h2>' +
        '<p class="suave"><span class="girador oscuro" style="display:inline-block;vertical-align:middle"></span> Buscando la ubicación del teléfono...</p></div>';
    }

    return '<div class="card"><h2>Dónde se levanta la infracción</h2>' +
      '<p class="suave">' + (g && g.estado === 'no'
        ? 'El teléfono no entregó la ubicación: la infracción se georreferencia con las coordenadas de la zona.'
        : 'La infracción se georreferencia con el GPS del teléfono.') + '</p>' +
      '<button type="button" class="btn btn-borde" data-accion="pedir-gps">Usar el GPS del teléfono</button></div>';
  }

  function vistaInfraccion() {
    var c = E.consulta || {};
    var motivos = E.motivos.length
      ? E.motivos.map(function (m) {
        return '<label class="motivo"><input type="radio" name="motivo" data-accion="elegir-motivo" data-clave="' + esc(m.clave) + '"' +
          (E.motivoElegido === m.clave ? ' checked' : '') + '>' +
          '<span><span class="texto">' + esc(m.texto) + '</span><br>' +
          '<span class="base">' + esc(m.base_legal) + '</span></span></label>';
      }).join('')
      : '<p class="suave">Los motivos se están pidiendo al servidor...</p>';

    var foto = '';
    if (E.fotoCargando) {
      foto = '<div class="foto-marco"><span class="girador"></span></div>';
    } else if (E.foto) {
      foto = '<div class="foto-marco"><img src="' + esc(E.foto.url) + '" alt="Foto de evidencia"></div>';
    } else {
      foto = '<div class="sin-foto">Sin foto: la infracción quedaría pendiente de foto</div>';
    }

    var zonas = E.zonas.length
      ? chipsZona('elegir-zona-infraccion', E.zonaInfraccion, false)
      : '<p class="suave">Las zonas no se han cargado todavía.</p>';

    var nota = '';
    if (E.notaCreada) {
      var n = E.notaCreada;
      nota = '<div class="card"><h2>Nota ' + esc(n.numero) + '</h2>' +
        '<p>' + esc(n.patente) + ' · ' + esc(n.zona) + ' · ' + esc(n.estado) + '</p>' +
        filaDato('Motivo', n.motivo) +
        filaDato('Monto', pesos(n.monto)) +
        filaDato('Foto', n.tiene_foto ? 'Sí, tomada ' + textoODefecto(n.foto_tomada_at, '') : 'Pendiente de foto') +
        (E.lecturaId ? '<p class="suave">La lectura #' + esc(E.lecturaId) + ' quedó revisada y enlazada a esta infracción.</p>' : '') +
        '</div>';
    }

    return '<div class="pantalla">' +
      encabezado('Levantar infracción', textoODefecto(c.patente, ''), 'volver-consulta') +
      '<div class="cuerpo">' + avisos(false) + nota +
      '<div class="card"><h2>Motivo</h2><p>El texto legal lo pone el servidor.</p>' + motivos + '</div>' +
      '<div class="card"><h2>Foto de evidencia (obligatoria)</h2>' + foto +
      '<div class="botones-foto">' +
      '<button type="button" class="btn btn-borde" data-accion="tomar-foto">Tomar foto</button>' +
      '<button type="button" class="btn btn-borde" data-accion="elegir-foto">Elegir foto</button>' +
      '</div>' +
      (E.foto ? '<button type="button" class="btn btn-borde" data-accion="quitar-foto" style="margin-top:8px">Quitar la foto</button>' : '') +
      '<input type="file" accept="image/*" capture="environment" data-foto="camara" class="oculto" hidden>' +
      '<input type="file" accept="image/*" data-foto="galeria" class="oculto" hidden>' +
      '</div>' +
      '<div class="card">' +
      '<label class="campo"><span>Patente</span><input type="text" value="' + esc(textoODefecto(c.patente, '')) + '" readonly></label>' +
      '<h2 style="margin:14px 0 6px">Zona donde se verificó (obligatoria)</h2>' + zonas +
      '<p class="pista" style="color:' + (E.zonaInfraccion ? 'var(--tinta-suave)' : 'var(--naranja-vencido)') + '">' +
      (E.zonaInfraccion
        ? 'Viene de la lectura. Cámbiala si la infracción es en otra zona.'
        : 'Elige la zona: la infracción se levanta en una sola.') + '</p>' +
      '</div>' +
      tarjetaGps() +
      '<div class="card">' +
      '<button type="button" class="btn btn-naranja" data-accion="levantar-infraccion"' + (E.cargando ? ' disabled' : '') + '>' +
      (E.cargando ? '<span class="girador"></span>' : 'Levantar infracción') + '</button>' +
      '<button type="button" class="btn btn-borde" data-accion="volver-consulta">Volver</button>' +
      '</div></div></div>';
  }

  function vistaListado() {
    var notas = E.infracciones.length
      ? E.infracciones.map(function (n) {
        var verde = String(n.estado || '').toLowerCase() === 'levantada';
        return '<div class="nota">' +
          '<div class="cabecera"><span class="patente">' + esc(n.patente) + '</span>' +
          (esDeHoy(n.fecha) ? '<span class="pastilla hoy">HOY</span>' : '') +
          '<span class="pastilla ' + (verde ? 'verde' : 'rojo') + '">' + esc(n.estado) + '</span></div>' +
          '<p class="numero">Nota ' + esc(n.numero) + '</p>' +
          '<p class="fecha">' + esc(n.fecha) + ' ' + esc(n.hora) + '</p>' +
          '<p class="motivo-texto">' + esc(n.motivo) + '</p>' +
          '<p class="base-legal">' + esc(n.base_legal) + '</p>' +
          filaDato('Zona', textoODefecto(n.lugar, textoODefecto(n.zona, '-'))) +
          filaDato('Monto', pesos(n.monto)) +
          filaDato('Foto', n.tiene_foto ? 'Sí, tomada ' + textoODefecto(n.foto_tomada_at, '') : 'Pendiente de foto') +
          '</div>';
      }).join('')
      : '<div class="card vacio"><h2>Todavía no hay infracciones</h2>' +
        '<p>Las que levantes desde la consulta o desde la bandeja aparecen aquí.</p></div>';

    return '<div class="pantalla">' +
      encabezado('Infracciones', E.cuenta + ' · ' + E.infracciones.length + ' registradas', 'salir') +
      '<div class="cuerpo">' + avisos(false) + notas + '</div>' +
      barraNavegacion('listado') + '</div>';
  }

  function vistaHistorial() {
    var eventos = E.historial.length
      ? '<div class="card">' + E.historial.map(function (ev) {
        var esInfraccion = String(ev.tipo || '') === 'Infraccion';
        return '<div class="evento' + (esInfraccion ? ' infraccion' : '') + '">' +
          '<span class="punto"></span>' +
          '<span class="detalle"><span class="tipo">' + esc(ev.tipo) + '</span><br>' +
          '<span class="meta">' + esc(textoODefecto(ev.fecha, '-')) + ' · ' + esc(textoODefecto(ev.zona, '-')) + '</span></span>' +
          '<span class="estado">' + esc(ev.estado) + '</span></div>';
      }).join('') + '</div>'
      : '<div class="card vacio"><h2>Sin historial</h2>' +
        '<p>Esta patente no tiene infracciones ni lecturas con resultado distinto de PAGANDO.</p></div>';

    return '<div class="pantalla">' +
      encabezado('Historial', E.consulta ? E.consulta.patente : (E.patente || 'Sin patente'), 'salir') +
      '<div class="cuerpo">' + avisos(false) + eventos + '</div>' +
      barraNavegacion('historial') + '</div>';
  }

  function render() {
    var raiz = document.getElementById('pantalla');
    var foco = document.activeElement && document.activeElement.id;
    var html = '';

    if (E.pantalla === 'login') html = vistaLogin();
    else if (E.pantalla === 'jornada') html = vistaJornada();
    else if (E.pantalla === 'consulta') html = vistaConsulta();
    else if (E.pantalla === 'infraccion') html = vistaInfraccion();
    else if (E.pantalla === 'bandeja') html = vistaBandeja();
    else if (E.pantalla === 'listado') html = vistaListado();
    else html = vistaHistorial();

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

  function cargarZonas() {
    if (!E.sesion) return;
    api.zonas(E.sesion.token).then(function (lista) {
      var todas = lista || [];
      var calle = todas.filter(function (z) {
        return String(z.tipo || '').toLowerCase() === 'calle';
      });
      E.zonas = calle.length ? calle : todas;
      render();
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

    E.cargando = true; E.error = null; E.avisoRed = null;
    render();

    var intentos = [clave].concat(CLAVES.filter(function (c) { return c !== clave; }));

    (function probar(indice) {
      if (indice >= intentos.length) {
        E.cargando = false;
        E.error = 'La cuenta o la clave no coinciden.';
        render();
        return;
      }
      api.ingreso(cuenta, intentos[indice], E.rol).then(function (data) {
        if (!data || !data.access_token) {
          throw new ErrorApi('SIN_TOKEN', 'La API no devolvió un token.', 500);
        }
        var rol = data.rol || E.rol;
        var sesion = {
          token: data.access_token,
          tipo: data.tipo || E.rol,
          rol: rol,
          sujetoId: data.sujeto_id || ''
        };
        guardar({ token: sesion.token, sujeto_id: sesion.sujetoId, cuenta: cuenta, rol: rol });
        E.cargando = false;
        E.sesion = sesion;
        E.rol = rol;
        E.cuenta = cuenta;
        E.pantalla = 'jornada';
        E.error = null;
        render();
        cargarZonas();
      }).catch(function (e) {
        if (e && e.red) { fallar(e); return; }
        if (e && e.codigo === 'CREDENCIALES_INVALIDAS' && indice + 1 < intentos.length) {
          probar(indice + 1);
          return;
        }
        if (e && e.codigo === 'CREDENCIALES_INVALIDAS') {
          E.cargando = false;
          E.error = 'Esa cuenta no entra como ' + (E.rol === 'fiscalizador' ? 'fiscalizador' : 'verificador') +
            '. Prueba con el otro rol.';
          render();
          return;
        }
        fallar(e);
      });
    })(0);
  }

  function salir() {
    var token = E.sesion && E.sesion.token;
    if (token) api.salir(token).catch(function () { /* el token se descarta igual */ });

    var g = guardado();
    delete g.token;
    delete g.sujeto_id;
    delete g.cuenta;
    delete g.rol;
    escribir(g);

    claveInfraccion = nuevaClave();

    var rol = E.rol;
    E = estadoInicial();
    E.rol = rol;
    E.cuenta = CUENTAS_DEMO[rol] || '';
    E.claveEscrita = CLAVES.length ? CLAVES[0] : '';
    render();
  }

  function comenzarJornada() {
    E.pantalla = 'consulta';
    E.error = null;
    E.exito = null;
    render();
    cargarZonas();
  }

  function consultar() {
    if (!E.sesion) return;
    if (!E.patente) {
      E.error = 'Escribe la patente a consultar.';
      render();
      return;
    }
    E.cargando = true; E.error = null; E.avisoRed = null; E.lectura = null; E.lecturaId = null; E.exito = null;
    render();

    var zona = E.zonaElegida;

    api.consultar(E.sesion.token, E.patente, zona).then(function (data) {
      var consulta = {
        resultado: textoODefecto(data.resultado, 'DESCONOCIDA'),
        detalle: textoODefecto(data.detalle, ''),
        patente: textoODefecto(data.patente, E.patente),
        estadia_id: data.estadia_id === null || data.estadia_id === undefined ? null : data.estadia_id,
        conductor_id: textoODefecto(data.conductor_id, null),
        ubicacion: data.ubicacion || null
      };
      E.consulta = consulta;

      // La verificación se registra sola: la lectura queda escrita con la
      // clave de idempotencia de la patente, la zona y el minuto.
      return api.lectura(E.sesion.token, consulta.patente, zona, claveDeLectura(consulta.patente, zona))
        .then(function (registro) {
          E.lectura = {
            resultado: textoODefecto(registro.resultado, consulta.resultado),
            detalle: textoODefecto(registro.detalle, consulta.detalle)
          };
          E.lecturaId = registro.lectura ? registro.lectura.id : null;
          E.cargando = false;
          E.error = null;
          E.exito = 'Verificación registrada automáticamente.';
          render();
        })
        .catch(function (e) {
          // La consulta sirvio: se muestra igual, con el aviso de que la
          // lectura no quedo escrita.
          E.cargando = false;
          if (e && e.red) E.avisoRed = e.mensaje; else E.error = e.mensaje;
          render();
        });
    }).catch(fallar);
  }

  function cargarBandeja() {
    if (!E.sesion) return;
    var filtros = { limite: 50 };

    if (E.filtroBandeja === 'sin-revisar') filtros.revisada = false;
    if (E.zonaElegida) filtros.zona = E.zonaElegida;

    api.bandeja(E.sesion.token, filtros).then(function (data) {
      E.lecturas = (data && data.lecturas) || [];
      render();
    }).catch(function (e) {
      if (e && e.red) E.avisoRed = e.mensaje; else E.error = e.mensaje;
      render();
    });
  }

  function revisarLectura(id) {
    if (!E.sesion || !esFiscalizador()) return;
    E.cargando = true; E.error = null; E.avisoRed = null; E.exito = null;
    render();

    api.revisar(E.sesion.token, id).then(function (data) {
      E.cargando = false;
      E.exito = data.ya_revisada
        ? 'Esa lectura ya estaba revisada por ' + textoODefecto(data.revisada_por, 'otro fiscalizador') + '.'
        : 'Lectura #' + data.id + ' revisada.';
      E.error = null;
      render();
      cargarBandeja();
    }).catch(fallar);
  }

  function infraccionDesdeLectura(id) {
    var lectura = null;
    E.lecturas.forEach(function (l) { if (String(l.id) === String(id)) lectura = l; });
    if (!lectura) return;

    E.consulta = {
      resultado: lectura.resultado,
      detalle: 'Lectura #' + lectura.id + ' registrada por ' + textoODefecto(lectura.fiscalizador, lectura.fiscalizador_id || '-') + '.',
      patente: lectura.patente,
      estadia_id: null,
      conductor_id: null,
      ubicacion: lectura.zona
        ? { zona: lectura.zona, nombre: lectura.zona_nombre, direccion: lectura.zona_direccion, comuna: null, lat: null, lng: null }
        : null
    };
    E.patente = lectura.patente;
    E.lecturaId = lectura.id;
    E.zonaInfraccion = lectura.zona || zonaSugerida();
    E.pantalla = 'infraccion';
    E.motivos = [];
    E.motivoElegido = null;
    E.foto = null;
    E.notaCreada = null;
    E.error = null;
    E.exito = null;
    render();
    cargarMotivos();
    pedirGps();
  }

  function zonaSugerida() {
    if (!E.zonas.length) return null;
    var deLaConsulta = E.consulta && E.consulta.ubicacion ? E.consulta.ubicacion.zona : null;
    if (deLaConsulta && E.zonas.some(function (z) { return z.id === deLaConsulta; })) return deLaConsulta;
    if (E.zonaElegida && E.zonas.some(function (z) { return z.id === E.zonaElegida; })) return E.zonaElegida;
    return null;
  }

  function cargarMotivos() {
    if (!E.sesion || !esFiscalizador()) return;
    api.motivos(E.sesion.token).then(function (lista) {
      E.motivos = lista || [];
      E.motivoElegido = E.motivos.length ? E.motivos[0].clave : null;
      render();
    }).catch(function (e) {
      if (e && e.red) E.avisoRed = e.mensaje; else E.error = e.mensaje;
      render();
    });
  }

  function abrirInfraccion() {
    if (!E.sesion || !E.consulta || !esFiscalizador()) return;
    E.pantalla = 'infraccion';
    E.motivos = [];
    E.motivoElegido = null;
    E.zonaInfraccion = zonaSugerida();
    E.foto = null;
    E.notaCreada = null;
    E.error = null;
    E.exito = null;
    render();
    cargarMotivos();
    pedirGps();
  }

  /**
   * La ubicación del telefono para georreferenciar la infracción.
   *
   * Si el navegador no la entrega, no se manda nada: la infraccion se
   * georreferencia con las coordenadas de la zona.
   */
  function pedirGps() {
    if (!navigator.geolocation) {
      E.gps = { estado: 'no' };
      render();
      return;
    }

    E.gps = { estado: 'pidiendo' };
    render();

    navigator.geolocation.getCurrentPosition(function (posicion) {
      E.gps = {
        estado: 'listo',
        lat: posicion.coords.latitude,
        lng: posicion.coords.longitude,
        precision: Math.round(posicion.coords.accuracy || 0)
      };
      render();
    }, function () {
      E.gps = { estado: 'no' };
      render();
    }, { enableHighAccuracy: true, timeout: 8000, maximumAge: 60000 });
  }

  function cargarFoto(archivo) {
    if (!archivo) return;
    E.fotoCargando = true;
    E.error = null;
    render();

    comprimirFoto(archivo).then(function (foto) {
      E.fotoCargando = false;
      E.foto = { base64: foto.base64, url: foto.url, nombre: archivo.name || 'evidencia.jpg' };
      render();
    }).catch(function (e) {
      E.fotoCargando = false;
      E.error = e.message || 'No se pudo leer la foto. Tómala de nuevo.';
      render();
    });
  }

  function levantarInfraccion() {
    if (!E.sesion || !E.consulta || !esFiscalizador()) return;

    if (!E.zonaInfraccion) { E.error = 'Elige la zona donde se verificó.'; render(); return; }
    if (!E.motivoElegido) { E.error = 'Elige el motivo de la infracción.'; render(); return; }
    if (!E.foto) { E.error = 'La foto de evidencia es obligatoria.'; render(); return; }

    E.cargando = true; E.error = null; E.avisoRed = null; E.exito = null;
    render();

    var datos = {
      patente: E.consulta.patente,
      zona: E.zonaInfraccion,
      motivo: E.motivoElegido,
      foto_base64: E.foto.base64,
      foto_nombre: E.foto.nombre || 'evidencia.jpg'
    };

    // La georreferenciación: el GPS del teléfono si está; si no, la API usa
    // las coordenadas de la zona.
    if (E.gps && E.gps.estado === 'listo') {
      datos.lat = E.gps.lat;
      datos.lng = E.gps.lng;
      datos.precision_m = E.gps.precision;
    }

    if (E.lecturaId) datos.lectura_id = E.lecturaId;

    api.levantar(E.sesion.token, datos, claveInfraccion).then(function (nota) {
      claveInfraccion = nuevaClave();
      E.cargando = false;
      E.notaCreada = nota;
      E.exito = 'Infracción ' + nota.numero + ' levantada.';
      E.error = null;
      render();
      cargarInfracciones();
    }).catch(fallar);
  }

  function cargarInfracciones() {
    if (!E.sesion || !esFiscalizador()) return;
    api.infracciones(E.sesion.token).then(function (lista) {
      E.infracciones = lista || [];
      render();
    }).catch(function (e) {
      if (e && e.red) E.avisoRed = e.mensaje; else E.error = e.mensaje;
      render();
    });
  }

  function cargarHistorial() {
    if (!E.sesion) return;
    if (!E.patente) {
      E.error = 'Primero consulta una patente.';
      render();
      return;
    }

    api.historial(E.sesion.token, E.patente).then(function (data) {
      E.historial = (data && data.historial) || [];
      E.pantalla = 'historial';
      E.error = null;
      render();
    }).catch(fallar);
  }

  function irA(pantalla) {
    E.pantalla = pantalla;
    E.error = null;
    E.exito = null;
    render();
    if (pantalla === 'listado') cargarInfracciones();
    else if (pantalla === 'consulta') cargarZonas();
    else if (pantalla === 'bandeja') cargarBandeja();
    else if (pantalla === 'historial' && E.patente) cargarHistorial();
  }

  // ------------------------------------------------------------ eventos

  var ACCIONES = {
    'ingresar': ingresar,
    'salir': salir,
    'elegir-rol': function (boton) {
      var rol = boton.getAttribute('data-rol');
      if (rol === E.rol) return;
      E.rol = rol;
      E.cuenta = CUENTAS_DEMO[rol] || '';
      E.error = null;
      E.avisoRed = null;
      render();
    },
    'comenzar-jornada': comenzarJornada,
    'consultar': consultar,
    'abrir-infraccion': abrirInfraccion,
    'historial': cargarHistorial,
    'volver-consulta': function () {
      E.pantalla = 'consulta';
      E.error = null;
      render();
      cargarZonas();
    },
    'levantar-infraccion': levantarInfraccion,
    'quitar-foto': function () { E.foto = null; render(); },
    'tomar-foto': function () { abrirSelector('camara'); },
    'elegir-foto': function () { abrirSelector('galeria'); },
    'pedir-gps': pedirGps,
    'navegar': function (boton) { irA(boton.getAttribute('data-pantalla')); },
    'filtro-bandeja': function (boton) {
      E.filtroBandeja = boton.getAttribute('data-filtro');
      render();
      cargarBandeja();
    },
    'revisar-lectura': function (boton) { revisarLectura(boton.getAttribute('data-id')); },
    'infraccion-desde-lectura': function (boton) { infraccionDesdeLectura(boton.getAttribute('data-id')); },
    'elegir-zona': function (boton) {
      var zona = boton.getAttribute('data-zona');
      E.zonaElegida = zona ? zona : null;
      render();
    },
    'elegir-zona-infraccion': function (boton) {
      var zona = boton.getAttribute('data-zona');
      E.zonaInfraccion = zona ? zona : null;
      E.error = null;
      render();
    },
    'elegir-motivo': function (boton) {
      E.motivoElegido = boton.getAttribute('data-clave');
      render();
    }
  };

  function abrirSelector(cual) {
    var entrada = document.querySelector('input[data-foto="' + cual + '"]');
    if (entrada) entrada.click();
  }

  document.getElementById('pantalla').addEventListener('click', function (ev) {
    var boton = ev.target.closest('[data-accion]');
    if (!boton || boton.disabled) return;
    var accion = ACCIONES[boton.getAttribute('data-accion')];
    if (accion) accion(boton);
  });

  document.getElementById('pantalla').addEventListener('change', function (ev) {
    var entrada = ev.target;
    if (entrada && entrada.matches('input[type="file"][data-foto]')) {
      cargarFoto(entrada.files && entrada.files[0]);
      return;
    }
    if (entrada && entrada.matches('input[name="motivo"]')) {
      E.motivoElegido = entrada.getAttribute('data-clave');
      render();
    }
  });

  document.getElementById('pantalla').addEventListener('input', function (ev) {
    var entrada = ev.target;
    if (!entrada || !entrada.id) return;

    if (entrada.id === 'patente') {
      E.patente = normalizarPatente(entrada.value);
      E.consulta = null;
      E.lectura = null;
      E.lecturaId = null;
      render();
    } else if (entrada.id === 'cuenta') {
      E.cuenta = entrada.value;
    } else if (entrada.id === 'clave') {
      E.claveEscrita = entrada.value;
    }
  });

  document.getElementById('pantalla').addEventListener('keydown', function (ev) {
    if (ev.key !== 'Enter') return;
    if (ev.target && (ev.target.id === 'cuenta' || ev.target.id === 'clave')) {
      ev.preventDefault();
      if (!E.cargando) ingresar();
    } else if (ev.target && ev.target.id === 'patente') {
      ev.preventDefault();
      if (!E.cargando) consultar();
    }
  });

  // ------------------------------------------------------------- arranque

  function iniciar() {
    var g = guardado();
    E.claveEscrita = CLAVES.length ? CLAVES[0] : '';

    if (g.token) {
      E.sesion = { token: g.token, tipo: g.rol || 'fiscalizador', rol: g.rol || 'fiscalizador', sujetoId: g.sujeto_id || '' };
      E.rol = E.sesion.rol;
      E.cuenta = g.cuenta || '';
      E.pantalla = 'jornada';
      render();
      cargarZonas();
      return;
    }

    // La demo entra con un clic: la cuenta de prueba y la clave de la API
    // quedan escritas. Se pueden cambiar, como en la app.
    E.rol = 'verificador';
    E.cuenta = CUENTAS_DEMO.verificador;
    render();
  }

  iniciar();
})();
