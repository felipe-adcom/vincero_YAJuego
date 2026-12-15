/**
 * Vincero · YAjuego: guarda en Drive los archivos diarios que llegan por correo.
 *
 * Qué hace
 *   1. Busca en Gmail los correos de YAjuego con asunto "BD ..." y adjuntos que aún no se han procesado.
 *   2. Guarda cada adjunto de datos (.xlsx, .xls, .csv, .zip) en la carpeta de Drive CARPETA.
 *      Si ya existe un archivo con el mismo nombre y tamaño, no lo duplica.
 *   3. Marca el correo con la etiqueta ETIQUETA para no volver a procesarlo.
 *   4. Copia los archivos de más de 8 MB en pedazos dentro de la subcarpeta "partes", porque el
 *      conector de Drive no descarga archivos de más de 10 MB. Los pedazos se unen en orden.
 *
 * Instalación (una sola vez)
 *   1. Entrar a https://script.google.com con la cuenta que recibe los correos y crear un proyecto nuevo.
 *   2. Pegar este código, guardar y ejecutar la función `instalar`. Aceptar los permisos que pide.
 *      `instalar` crea la carpeta, la etiqueta y una ejecución diaria a las 8 a. m. (hora de Bogotá),
 *      y procesa de una vez los correos pendientes.
 *   3. Si hay muchos correos atrasados y la primera ejecución se corta por tiempo, ejecutar `procesar`
 *      de nuevo: sigue donde quedó.
 *
 * Los archivos tienen datos personales: la carpeta queda privada en el Drive de quien instala el script.
 */

const CONSULTA = 'from:yajuego.co subject:BD has:attachment';
const CARPETA = 'YAjuego BD';
const ETIQUETA = 'Vincero/BD procesado';
const EXTENSIONES = /\.(xlsx|xls|csv|zip)$/i;
const HORA = 8;                       // hora local del proyecto (configurar la zona en Configuración del proyecto)
const LIMITE_MS = 5 * 60 * 1000;      // Apps Script corta a los 6 minutos; paramos antes
const SUBCARPETA_PARTES = 'partes';
const TAM_PARTE = 8 * 1000 * 1000;    // el conector de Drive no descarga archivos de más de 10 MB

function instalar() {
  carpeta_();
  etiqueta_();
  ScriptApp.getProjectTriggers()
    .filter(t => t.getHandlerFunction() === 'procesar')
    .forEach(t => ScriptApp.deleteTrigger(t));
  ScriptApp.newTrigger('procesar').timeBased().everyDays(1).atHour(HORA).create();
  procesar();
}

function procesar() {
  const inicio = Date.now();
  const carpeta = carpeta_();
  const etiqueta = etiqueta_();
  const existentes = indice_(carpeta);
  const hilos = GmailApp.search(`${CONSULTA} -label:${ETIQUETA.toLowerCase().replace(/[\/ ]/g, '-')}`, 0, 100).reverse(); // del más antiguo al más reciente

  let guardados = 0, omitidos = 0, correos = 0;
  for (const hilo of hilos) {
    if (Date.now() - inicio > LIMITE_MS) {
      Logger.log('Se alcanzó el límite de tiempo; ejecutar `procesar` de nuevo para continuar.');
      break;
    }
    for (const mensaje of hilo.getMessages()) {
      for (const adjunto of mensaje.getAttachments({includeInlineImages: false})) {
        const nombre = adjunto.getName();
        if (!EXTENSIONES.test(nombre)) continue;
        const clave = `${nombre}|${adjunto.getSize()}`;
        if (existentes.has(clave)) { omitidos++; continue; }
        carpeta.createFile(adjunto.copyBlob()).setName(nombre);
        existentes.add(clave);
        guardados++;
      }
    }
    hilo.addLabel(etiqueta);
    correos++;
  }
  Logger.log(`Correos procesados: ${correos} · archivos guardados: ${guardados} · ya existían: ${omitidos}`);
  partir_(carpeta, inicio);
}

/** Ejecutar a mano para partir solo los archivos grandes que ya están en la carpeta. */
function partir() {
  partir_(carpeta_(), Date.now());
}

/**
 * Copia cada archivo de más de TAM_PARTE bytes en pedazos ("<nombre>.parte1de3", ...) dentro de la
 * subcarpeta SUBCARPETA_PARTES. Los pedazos se unen en orden para recuperar el archivo original.
 * El archivo original no se toca.
 */
function partir_(carpeta, inicio) {
  const destino = subcarpeta_(carpeta, SUBCARPETA_PARTES);
  const hechos = new Set();
  const it = destino.getFiles();
  while (it.hasNext()) hechos.add(it.next().getName());

  let partidos = 0;
  const archivos = carpeta.getFiles();
  while (archivos.hasNext()) {
    const f = archivos.next();
    const tam = f.getSize();
    if (tam <= TAM_PARTE || !EXTENSIONES.test(f.getName())) continue;
    const n = Math.ceil(tam / TAM_PARTE);
    if (hechos.has(`${f.getName()}.parte${n}de${n}`)) continue;
    if (Date.now() - inicio > LIMITE_MS) {
      Logger.log('Se alcanzó el límite de tiempo al partir archivos; ejecutar `partir` de nuevo para continuar.');
      break;
    }
    const bytes = f.getBlob().getBytes();
    for (let i = 0; i < n; i++) {
      const nombre = `${f.getName()}.parte${i + 1}de${n}`;
      if (hechos.has(nombre)) continue;
      destino.createFile(Utilities.newBlob(bytes.slice(i * TAM_PARTE, (i + 1) * TAM_PARTE), 'application/octet-stream', nombre));
    }
    partidos++;
  }
  Logger.log(`Archivos grandes partidos: ${partidos}`);
}

function subcarpeta_(carpeta, nombre) {
  const it = carpeta.getFoldersByName(nombre);
  return it.hasNext() ? it.next() : carpeta.createFolder(nombre);
}

function carpeta_() {
  const it = DriveApp.getFoldersByName(CARPETA);
  return it.hasNext() ? it.next() : DriveApp.createFolder(CARPETA);
}

function etiqueta_() {
  return GmailApp.getUserLabelByName(ETIQUETA) || GmailApp.createLabel(ETIQUETA);
}

function indice_(carpeta) {
  const claves = new Set();
  const it = carpeta.getFiles();
  while (it.hasNext()) {
    const f = it.next();
    claves.add(`${f.getName()}|${f.getSize()}`);
  }
  return claves;
}
