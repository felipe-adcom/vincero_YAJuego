-- =====================================================================
-- Plan diario de contactos (SMS + correo). Requiere las variables de
-- 40_audiencias.sql más las de la política de contacto (config.CONTACTO),
-- `festivos` y la tabla main.secuencia_csv (campanas/secuencias.csv).
--
-- Reglas, en orden:
-- 1) Un jugador tiene como máximo UN episodio de campaña activo. Entra a la campaña
--    de mayor prioridad para la que califica (mart.audiencia_sms_detalle) y no puede
--    repetir la misma campaña antes de `dias_reingreso_campana`.
-- 2) El episodio se cierra cuando el jugador cumple el objetivo, deja de ser
--    contactable o aparece una señal de juego responsable, o cuando termina su secuencia.
-- 3) Cada campaña tiene una secuencia de pasos (día, canal). Cada día se envía como
--    máximo un paso por jugador y solo si se respetan los topes:
--    `max_contactos_dia`, `dias_entre_contactos` y `dias_entre_sms`.
--    Sin el canal del paso, se usa el otro canal disponible.
-- 4) El grupo de control (global, fijo por jugador) abre episodios para poder medir,
--    pero nunca recibe contactos.
-- 5) Sin envíos en domingos ni festivos (Ley 2300 de 2023). Si se supera el cupo
--    diario de un canal, se envía por prioridad de campaña y el resto queda para el día siguiente.
--
-- El historial vive en el esquema `ops`, que NO se reconstruye en cada corrida.
-- Volver a correr el mismo día reemplaza solo el plan de ese día.
-- Antes del inicio del piloto (config.INICIO_PILOTO) se usa `ops_simulacion`, que se
-- borra en cada corrida: muestra el plan que saldría si el piloto empezara el día siguiente.
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS {ops};
CREATE TABLE IF NOT EXISTS {ops}.episodio (
    player_id VARCHAR, campana VARCHAR, prioridad INTEGER, grupo VARCHAR,
    fecha_inicio DATE, fecha_fin DATE, motivo_fin VARCHAR, version_reglas VARCHAR);
CREATE TABLE IF NOT EXISTS {ops}.contacto (
    fecha DATE, player_id VARCHAR, campana VARCHAR, paso INTEGER, canal VARCHAR,
    canal_secuencia VARCHAR, fecha_inicio_episodio DATE);

-- Próximo día hábil de envío después del corte.
SET VARIABLE fecha_plan = (
    SELECT min(d)::DATE FROM range(getvariable('corte')::DATE + 1, getvariable('corte')::DATE + 10, INTERVAL 1 DAY) t(d)
    WHERE dayofweek(d) <> 0 AND NOT list_contains(getvariable('festivos'), d::DATE));

-- Idempotencia: deshacer lo que se haya planeado para esta misma fecha.
DELETE FROM {ops}.contacto WHERE fecha >= getvariable('fecha_plan');
DELETE FROM {ops}.episodio WHERE fecha_inicio >= getvariable('fecha_plan');
UPDATE {ops}.episodio SET fecha_fin = NULL, motivo_fin = NULL WHERE fecha_fin >= getvariable('fecha_plan');

CREATE OR REPLACE TABLE mart.secuencia AS
SELECT campana, paso::INTEGER AS paso, dia::INTEGER AS dia, canal, razon FROM main.secuencia_csv;

-- 2) Cerrar episodios activos.
CREATE OR REPLACE TEMP TABLE cierre AS
SELECT e.player_id, e.campana, e.fecha_inicio,
    CASE
        WHEN e.campana IN ('ACT01', 'ACT05') AND j.rec_n > 0 THEN 'objetivo_cumplido'
        WHEN e.campana = 'ONB02' AND j.rec_n >= 2 THEN 'objetivo_cumplido'
        WHEN e.campana = 'XS03' AND j.apu_n > 0 THEN 'objetivo_cumplido'
        WHEN e.campana IN ('RET04', 'REC06') AND j.ultima_actividad_obs::DATE >= e.fecha_inicio THEN 'objetivo_cumplido'
        WHEN s.senal_revision_juego_responsable THEN 'senal_juego_responsable'
        WHEN coalesce(j.estado_cuenta_cod, 0) <> 1 THEN 'cuenta_no_activa'
        WHEN getvariable('fecha_plan') > e.fecha_inicio + (SELECT max(dia) FROM mart.secuencia q WHERE q.campana = e.campana) + 7
             THEN 'secuencia_terminada'
    END AS motivo
FROM {ops}.episodio e
LEFT JOIN mart.jugador_resumen j USING (player_id)
LEFT JOIN mart.segmento_jugador s USING (player_id)
WHERE e.fecha_fin IS NULL;

UPDATE {ops}.episodio e SET fecha_fin = getvariable('fecha_plan'), motivo_fin = c.motivo
FROM cierre c
WHERE c.motivo IS NOT NULL AND e.player_id = c.player_id AND e.campana = c.campana
  AND e.fecha_inicio = c.fecha_inicio AND e.fecha_fin IS NULL;

-- 1) Abrir episodios nuevos.
INSERT INTO {ops}.episodio
SELECT d.player_id, d.campana, d.prioridad, d.grupo, getvariable('fecha_plan'), NULL, NULL, d.version_reglas
FROM mart.audiencia_sms_detalle d
WHERE d.resultado = 'seleccionado'
  AND NOT EXISTS (SELECT 1 FROM {ops}.episodio e WHERE e.player_id = d.player_id AND e.fecha_fin IS NULL)
  AND NOT EXISTS (SELECT 1 FROM {ops}.episodio e WHERE e.player_id = d.player_id AND e.campana = d.campana
                  AND e.fecha_inicio > getvariable('fecha_plan') - getvariable('dias_reingreso_campana'));

-- 3) Pasos que vencen hoy, con topes de frecuencia.
CREATE OR REPLACE TEMP TABLE pendiente AS
WITH activos AS (
    SELECT e.* FROM {ops}.episodio e WHERE e.fecha_fin IS NULL AND e.grupo = 'envio'
),
pasos AS (
    SELECT a.player_id, a.campana, a.prioridad, a.fecha_inicio, q.paso, q.canal AS canal_secuencia
    FROM activos a JOIN mart.secuencia q USING (campana)
    WHERE a.fecha_inicio + q.dia <= getvariable('fecha_plan')
      AND NOT EXISTS (SELECT 1 FROM {ops}.contacto c WHERE c.player_id = a.player_id AND c.campana = a.campana
                      AND c.fecha_inicio_episodio = a.fecha_inicio AND c.paso = q.paso)
    QUALIFY row_number() OVER (PARTITION BY a.player_id ORDER BY q.paso) = 1
),
historial AS (
    SELECT player_id, max(fecha) AS ultimo_contacto, max(fecha) FILTER (WHERE canal = 'sms') AS ultimo_sms
    FROM {ops}.contacto GROUP BY 1
)
SELECT p.*, d.tiene_sms, d.tiene_correo,
    CASE WHEN p.canal_secuencia = 'sms' AND d.tiene_sms THEN 'sms'
         WHEN p.canal_secuencia = 'correo' AND d.tiene_correo THEN 'correo'
         WHEN d.tiene_sms THEN 'sms'
         WHEN d.tiene_correo THEN 'correo' END AS canal,
    h.ultimo_contacto, h.ultimo_sms
FROM pasos p
JOIN mart.audiencia_sms_detalle d ON d.player_id = p.player_id AND d.campana = p.campana
LEFT JOIN historial h ON h.player_id = p.player_id;
-- Nota: si el jugador ya no califica hoy para su campaña (no aparece en audiencia_sms_detalle),
-- sus pasos pendientes no se envían; el episodio se cerrará por objetivo o por fin de secuencia.

CREATE OR REPLACE TEMP TABLE hoy AS
SELECT *, row_number() OVER (PARTITION BY canal ORDER BY prioridad, hash(player_id || getvariable('fecha_plan')::VARCHAR)) AS turno
FROM pendiente
WHERE canal IS NOT NULL
  AND (ultimo_contacto IS NULL OR getvariable('fecha_plan') - ultimo_contacto >= getvariable('dias_entre_contactos'))
  AND (canal <> 'sms' OR ultimo_sms IS NULL OR getvariable('fecha_plan') - ultimo_sms >= getvariable('dias_entre_sms'));

INSERT INTO {ops}.contacto
SELECT getvariable('fecha_plan'), player_id, campana, paso, canal, canal_secuencia, fecha_inicio
FROM hoy
WHERE turno <= CASE canal WHEN 'sms' THEN getvariable('cupo_sms_dia') ELSE getvariable('cupo_correo_dia') END;

-- Plan operativo del día: lo mínimo para enviar y controlar.
CREATE OR REPLACE TABLE mart.plan_contacto AS
SELECT c.fecha, c.canal, c.campana, c.paso, c.player_id,
       CASE WHEN c.canal = 'sms' THEN j.telefono_10 END AS telefono,
       CASE WHEN c.canal = 'correo' THEN r.email END AS correo,
       d.variante_copy,
       CASE WHEN dayofweek(c.fecha) = 6 THEN 'sáb 09:00-15:00'
            ELSE CASE d.franja_habitual WHEN 'tarde' THEN '12:00-15:00' WHEN 'noche' THEN '17:00-19:00' ELSE '09:00-11:00' END
       END AS ventana_envio,
       c.fecha_inicio_episodio,
       'pendiente_validacion_consentimiento_autoexclusion' AS estado_activacion
FROM {ops}.contacto c
JOIN mart.audiencia_sms_detalle d ON d.player_id = c.player_id AND d.campana = c.campana
JOIN mart.jugador_resumen j ON j.player_id = c.player_id
LEFT JOIN core.registro r ON r.player_id = c.player_id
WHERE c.fecha = getvariable('fecha_plan');

-- Resumen sin datos personales.
CREATE OR REPLACE TABLE mart.plan_contacto_resumen AS
SELECT getvariable('fecha_plan') AS fecha_plan,
       k.campana, k.prioridad,
       (SELECT count(*) FROM {ops}.episodio e WHERE e.campana = k.campana AND e.fecha_fin IS NULL AND e.grupo = 'envio') AS episodios_activos_envio,
       (SELECT count(*) FROM {ops}.episodio e WHERE e.campana = k.campana AND e.fecha_fin IS NULL AND e.grupo = 'control') AS episodios_activos_control,
       (SELECT count(*) FROM {ops}.episodio e WHERE e.campana = k.campana AND e.fecha_inicio = getvariable('fecha_plan')) AS episodios_nuevos,
       (SELECT count(*) FROM mart.plan_contacto p WHERE p.campana = k.campana AND p.canal = 'sms') AS sms_hoy,
       (SELECT count(*) FROM mart.plan_contacto p WHERE p.campana = k.campana AND p.canal = 'correo') AS correos_hoy,
       (SELECT count(*) FROM hoy h WHERE h.campana = k.campana) - (SELECT count(*) FROM mart.plan_contacto p WHERE p.campana = k.campana) AS aplazados_por_cupo,
       (SELECT count(*) FROM pendiente p WHERE p.campana = k.campana) - (SELECT count(*) FROM hoy h WHERE h.campana = k.campana) AS aplazados_por_tope
FROM mart.campana_catalogo k ORDER BY k.prioridad;
