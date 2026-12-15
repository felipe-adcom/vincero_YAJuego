"""Parámetros centrales del pipeline YAjuego CRM.

Todo lo que cambia entre ejecuciones (fecha de corte, versión de reglas, semilla
de grupos de control) vive aquí para que cada resultado sea reproducible.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RAW_DIR = ROOT / "data" / "raw"            # originales, nunca se modifican
DB_PATH = ROOT / "data" / "warehouse" / "yajuego.duckdb"
EXPORT_DIR = ROOT / "data" / "exports"     # salidas con datos personales (no versionadas)
REPORT_DIR = ROOT / "reports"              # salidas agregadas, sin datos personales
SQL_DIR = ROOT / "sql"

# Fecha de corte: último instante que cubren el análisis, los segmentos, las audiencias y los exportes.
FECHA_CORTE = None  # None: el corte es el último día con datos cargados
# Inicio de la ventana observada de transacciones (primer día de las bases).
INICIO_OBSERVACION = "2026-07-01 00:00:00"

# Versión de las reglas de segmentación y campañas. Cambiarla cuando cambie una regla.
VERSION_REGLAS = "v1.0"

# Semilla para asignar grupos de control de forma determinística y repetible.
SEMILLA_CONTROL = "yajuego-sms-2026-10"

# Firma de columnas para reconocer el tipo de archivo por su contenido (no por su nombre).
FIRMAS = {
    "registros": {"ID", "Mobilephone", "Kyc", "Insert Date"},
    "recargas": {"Id", "Client ID", "Amount", "Charge", "Status", "Insert Date"},
    "retiros": {"Id", "Client ID", "Requested Amount", "Net Amount", "Last Update"},
    "apuestas": {"Bet ID", "Client ID", "Stake", "Total Odd", "Status", "Insert Date"},
    "casino": {"Bet Id", "Client Id", "Provider", "Game", "Stake", "Win", "Placed Date"},
}
# Identificador de transacción/registro de cada fuente (para deduplicar y detectar correcciones).
COLUMNA_ID = {"registros": "ID", "recargas": "Id", "retiros": "Id", "apuestas": "Bet ID", "casino": "Bet Id"}
# Un archivo nuevo reemplaza a uno anterior de la misma fuente si su periodo lo contiene
# y comparte al menos esta proporción de identificadores (corrección o re-exportación).
UMBRAL_REEMPLAZO = 0.5
# Columna de fecha que define el periodo real que cubre cada fuente.
COLUMNA_PERIODO = {
    "registros": "Insert Date",
    "recargas": "Insert Date",
    "retiros": "Last Update",   # el export de retiros se corta por fecha de procesamiento
    "apuestas": "Insert Date",
    "casino": "Placed Date",
}

# ---------------------------------------------------------------------------
# Política de contacto diario (SMS + correo) del piloto.
# El grupo de control es global y fijo por jugador durante todo el piloto: no recibe
# SMS ni correos de ninguna campaña, para que el efecto medido incluya ambos canales.
SEMILLA_HOLDOUT = "yajuego-piloto-2026-12"
# Primer día de envíos reales (AAAA-MM-DD). Mientras sea None, el plan diario se calcula
# en modo simulación y no deja historial.
INICIO_PILOTO = None
PCT_HOLDOUT = 20
CONTACTO = {
    "max_contactos_dia": 1,        # por jugador, sumando canales
    "dias_entre_contactos": 2,     # separación mínima entre dos contactos al mismo jugador
    "dias_entre_sms": 7,           # máximo un SMS por jugador cada 7 días
    "dias_reingreso_campana": 30,  # no repetir la misma campaña antes de cerrar su ventana de medición
    "cupo_sms_dia": 10000,         # 300.000 SMS al mes / 30
    "cupo_correo_dia": 20000,
}
# Días sin envíos comerciales (Ley 2300 de 2023: sin domingos ni festivos). Festivos de Colombia
# durante el piloto; confirmar con el calendario oficial antes de cada mes.
FESTIVOS = ["2026-12-08", "2026-12-25", "2027-01-01", "2027-01-11", "2027-03-22", "2027-03-25", "2027-03-26"]
