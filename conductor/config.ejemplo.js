// ==========================================================================
// DONDE VA LA URL DE LA API
//
// Copia este archivo como config.js (al lado de app.js) y pon aqui la URL
// de la API que va a usar esta maqueta:
//
//   window.APPARKO_API_BASE = 'http://127.0.0.1:8000/api/v1';
//
// Si no lo pones, la maqueta usa la API de la demo publicada.
// ==========================================================================
window.APPARKO_API_BASE = 'http://127.0.0.1:8000/api/v1';

// ==========================================================================
// DONDE VAN LOS ENLACES DE ESTA PAGINA
//
// Copia este archivo como config.js (al lado de app.js) y pon aqui las
// direcciones de las partes de la demo que va a usar esta maqueta.
//
// En la demo publicada quedan estas:
//
//   window.APPARKO_ENLACES = {
//     hub: '/demo/',
//     pagar: 'https://d2nz0zd8k4ega4.cloudfront.net/pagar'
//   };
//
// Si no se pone nada, queda la direccion de la demo publicada.
// ==========================================================================
window.APPARKO_ENLACES = {};

// La clave de la API con la que entra la demo del conductor.
//
// Este archivo NO se guarda en el repositorio: lo escribe
// aws/scripts/publicar-conductor.sh con las claves que estan en el .env de la
// instancia, y lo sube junto con la maqueta. Copialo como config.js si quieres
// probar la maqueta en local.
window.APPARKO_CLAVES = ['clave-activa-de-la-instancia', 'clave-anterior'];
