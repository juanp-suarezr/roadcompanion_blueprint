# Contrato de API REST — Estela Backend (v1)

Arquitectura **Local-First**: la app Flutter opera 100 % offline con almacenamiento local y usa esta API para:
1. Consultar configuración remota (`app_config`), estado de anuncios y suscripción (`free` / `trial` / `pro` / `plus`) incluso **sin login** mediante `device_uuid`.
2. Autenticar opcionalmente con **Google Sign-In**, vincular `device_uuid` al usuario y emitir un token `Bearer` (JWT HS256).
3. Respaldar y sincronizar de forma **idempotente por `local_uuid`** motos (`motorcycles`), anclas de odómetro (`odometer_anchors`), tanqueadas (`fuel_logs`), tramos (`trip_sessions`) y mantenimientos (`maintenance_reminders`).
4. Consultar el mapa comunitario de **Aliados Estela v2** (`places`).

---

## Convenciones generales

- **Base URL:** `https://api.tudominio.com` (o `https://tudominio.com/estela_api`)
- **Content-Type:** `application/json; charset=utf-8`
- **Fechas:** ISO-8601 UTC (`2026-12-23T13:30:00Z`)
- **Autenticación:** Header `Authorization: Bearer <token>` en endpoints protegidos (`/api/sync/*`).
- **Formato de error estándar:**
```json
{
  "ok": false,
  "error": {
    "code": "INVALID_TOKEN",
    "message": "El token Bearer es inválido o expiró."
  }
}
```

---

## 1. `GET /api/health`

Comprueba que el servicio PHP y la conexión PDO hacia MySQL/MariaDB respondan correctamente.

### Response `200 OK`
```json
{
  "ok": true,
  "service": "estela-api",
  "version": "1.0.0",
  "env": "production",
  "database": "connected",
  "server_time_utc": "2026-12-23T13:30:00Z"
}
```

### Response `503 Service Unavailable` (si falla MySQL)
```json
{
  "ok": false,
  "service": "estela-api",
  "database": "error",
  "error": {
    "code": "DB_UNAVAILABLE",
    "message": "No fue posible conectar con la base de datos."
  }
}
```

---

## 2. `POST /api/device/status`

Registra o actualiza el dispositivo anónimo (`device_uuid`) y retorna `app_config` + estado efectivo de suscripción y anuncios, **sin requerir inicio de sesión**. Si además se envía `Authorization: Bearer <token>`, resuelve la suscripción asociada al usuario autenticado.

### Request
```json
{
  "device_uuid": "9c2e8a40-7b1f-4d8e-9a11-2a3b4c5d6e7f",
  "platform": "android",
  "app_version": "1.0.0",
  "os_version": "Android 16",
  "device_model": "Pixel 8"
}
```

### Response `200 OK`
```json
{
  "ok": true,
  "server_time_utc": "2026-12-23T13:30:00Z",
  "device": {
    "device_uuid": "9c2e8a40-7b1f-4d8e-9a11-2a3b4c5d6e7f",
    "linked_user_id": null
  },
  "subscription": {
    "plan": "free",
    "status": "active",
    "provider": "offline_trial",
    "expires_at": null,
    "feature_overrides": {}
  },
  "ads": {
    "enabled": true
  },
  "app_config": {
    "ads_enabled_free": true,
    "ads_enabled_pro": false,
    "min_app_version": "1.0.0",
    "latest_app_version": "1.0.0",
    "force_update": false,
    "beta_message": "",
    "beta_banner_enabled": false,
    "trial_days": 7,
    "trial_trips_limit": 7,
    "places_v2_enabled": false
  },
  "update_required": false
}
```

---

## 3. `POST /api/auth/google`

Valida el `id_token` emitido por Google Sign-In contra `https://oauth2.googleapis.com/tokeninfo` (verificando audiencia `GOOGLE_WEB_CLIENT_ID`), crea/actualiza el registro en `users`, vincula `device_uuid` en `devices` y devuelve el token `Bearer` junto con el estado efectivo de `subscription` y `ads`.

### Request
```json
{
  "id_token": "eyJhbGciOiJSUzI1NiIsImtpZCI6...",
  "device_uuid": "9c2e8a40-7b1f-4d8e-9a11-2a3b4c5d6e7f",
  "platform": "android",
  "app_version": "1.0.0",
  "os_version": "Android 16",
  "device_model": "Pixel 8"
}
```

### Response `200 OK`
```json
{
  "ok": true,
  "token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9...",
  "token_type": "Bearer",
  "expires_in": 2592000,
  "user": {
    "id": 42,
    "google_uid": "110248495921238986420",
    "email": "rider@ejemplo.com",
    "display_name": "Juan Carlos",
    "avatar_url": "https://lh3.googleusercontent.com/..."
  },
  "subscription": {
    "plan": "pro",
    "status": "active",
    "provider": "google_play",
    "product_id": "estela_pro_lifetime",
    "expires_at": null,
    "feature_overrides": {}
  },
  "ads": {
    "enabled": false
  }
}
```

### Errores posibles
- `400 VALIDATION_ERROR`: falta `id_token` o `device_uuid`.
- `401 INVALID_GOOGLE_TOKEN`: token rechazado por Google o `aud` no coincide con `GOOGLE_WEB_CLIENT_ID`.

---

## 4. `POST /api/sync/push` (Requiere `Authorization: Bearer <token>`)

Sincroniza en lote (upsert idempotente por `local_uuid`) los registros creados/modificados/eliminados en el teléfono.
- Si un `local_uuid` ya existe para el mismo usuario, solo se sobrescribe si `client_updated_at >= registro_actual.client_updated_at` (resolución *last-write-wins* segura).
- Las referencias a motos en `odometer_anchors`, `fuel_logs`, `trip_sessions` y `maintenance_reminders` usan `motorcycle_local_uuid`.
- Los borrados se representan con `deleted_at` (soft-delete) para propagarse a otros dispositivos del mismo usuario.

### Request
```json
{
  "device_uuid": "9c2e8a40-7b1f-4d8e-9a11-2a3b4c5d6e7f",
  "motorcycles": [
    {
      "local_uuid": "moto-stormblue-001",
      "custom_name": "StormBlue",
      "brand": "Royal Enfield",
      "brand_preset": "royal_enfield",
      "model_name": "Meteor 350",
      "plate_number": "ABC12G",
      "tank_capacity_liters": 15.0,
      "has_first_service": true,
      "first_service_km": 500.0,
      "recurring_service_interval_km": 5000.0,
      "chain_interval_km": 500.0,
      "paired_tripper_mac": "AA:BB:CC:DD:EE:FF",
      "paired_tripper_name": "RE_DISP",
      "is_primary": true,
      "deleted_at": null,
      "client_updated_at": "2026-12-23T12:00:00Z"
    }
  ],
  "odometer_anchors": [
    {
      "local_uuid": "anchor-001",
      "motorcycle_local_uuid": "moto-stormblue-001",
      "odometer_km": 12450.5,
      "source": "manual_adjust",
      "previous_estimated_km": 12300.0,
      "delta_km": 150.5,
      "recorded_at": "2026-12-23T12:05:00Z",
      "deleted_at": null,
      "client_updated_at": "2026-12-23T12:05:00Z"
    }
  ],
  "fuel_logs": [
    {
      "local_uuid": "fuel_1766491200000",
      "motorcycle_local_uuid": "moto-stormblue-001",
      "logged_at": "2026-12-23T11:30:00Z",
      "odometer_km": 12450.5,
      "volume_amount": 2.45,
      "volume_unit": "gal",
      "total_cost": 38500,
      "currency": "COP",
      "is_full_tank": true,
      "station_name": "Terpel El Cable",
      "notes": "Corriente",
      "deleted_at": null,
      "client_updated_at": "2026-12-23T11:30:00Z"
    }
  ],
  "trip_sessions": [
    {
      "local_uuid": "trip_1766490000000",
      "motorcycle_local_uuid": "moto-stormblue-001",
      "started_at": "2026-12-23T10:00:00Z",
      "ended_at": "2026-12-23T10:42:00Z",
      "distance_km": 28.45,
      "duration_seconds": 2520,
      "mode": "guided_bridge",
      "had_external_navigation": true,
      "point_count": 68,
      "estimated_avg_speed_kmh": 40.64,
      "odometer_start_km": 12422.05,
      "odometer_end_km": 12450.5,
      "deleted_at": null,
      "client_updated_at": "2026-12-23T10:42:05Z"
    }
  ],
  "maintenance_reminders": [
    {
      "local_uuid": "maint_1766480000000",
      "motorcycle_local_uuid": "moto-stormblue-001",
      "title": "Revisión 500 km",
      "category": "service",
      "trigger_type": "km",
      "last_service_km": 0,
      "interval_km": 500,
      "next_due_km": 500,
      "next_override_due_km": 5000,
      "recurring_interval_km": 5000,
      "next_due_date": null,
      "is_active": true,
      "deleted_at": null,
      "client_updated_at": "2026-12-23T09:00:00Z"
    }
  ]
}
```

### Response `200 OK`
```json
{
  "ok": true,
  "server_time_utc": "2026-12-23T13:31:00Z",
  "counts": {
    "motorcycles": 1,
    "odometer_anchors": 1,
    "fuel_logs": 1,
    "trip_sessions": 1,
    "maintenance_reminders": 1
  },
  "warnings": []
}
```

---

## 5. `GET /api/sync/pull` (Requiere `Authorization: Bearer <token>`)

Descarga los registros actualizados del usuario (para respaldo inicial al cambiar de teléfono o sincronización incremental usando `?since=`).

### Query Params
- `since` *(opcional)*: timestamp ISO-8601 UTC (ej. `2026-12-20T00:00:00Z`). Si se omite, devuelve el historial completo del usuario.

### Response `200 OK`
```json
{
  "ok": true,
  "server_time_utc": "2026-12-23T13:32:00Z",
  "since": "2026-12-20T00:00:00Z",
  "data": {
    "motorcycles": [
      {
        "local_uuid": "moto-stormblue-001",
        "custom_name": "StormBlue",
        "brand": "Royal Enfield",
        "brand_preset": "royal_enfield",
        "model_name": "Meteor 350",
        "plate_number": "ABC12G",
        "tank_capacity_liters": 15.0,
        "has_first_service": true,
        "first_service_km": 500.0,
        "recurring_service_interval_km": 5000.0,
        "chain_interval_km": 500.0,
        "paired_tripper_mac": "AA:BB:CC:DD:EE:FF",
        "paired_tripper_name": "RE_DISP",
        "is_primary": true,
        "deleted_at": null,
        "client_updated_at": "2026-12-23T12:00:00Z",
        "updated_at": "2026-12-23T13:31:00Z"
      }
    ],
    "odometer_anchors": [],
    "fuel_logs": [],
    "trip_sessions": [],
    "maintenance_reminders": []
  }
}
```

---

## 6. `GET /api/places` (Directorio Motero y Aliados Estela)

Consulta negocios y aliados verificados con soporte de **directorio sin coordenadas** (`city`, `category`, `q`) o **búsqueda por cercanía** cuando se incluyen `lat` y `lng`.

### Query Params
- `department_code` *(opcional)*: código DIVIPOLA de 2 dígitos del departamento (ej. `05`, `17`, `66`)
- `municipality_code` *(opcional)*: código DIVIPOLA de 5 dígitos del municipio (ej. `05001`, `66682`, `15407`)
- `city` *(opcional)*: filtro parcial insensible a mayúsculas por ciudad (ej. `Medellín`, `Bogotá`, `Pasto`)
- `category` *(opcional)*: `taller`, `repuestos`, `lubricantes`, `lavadero`, `app_servicios`, `hotel`, `restaurante`, `grua` (además de categorías v2: `workshop`, `cafe`, `club`, `re_dealer`, `tire_shop`, `gas_station`, `viewpoint`, `lodging`, `other`)
- `q` *(opcional)*: búsqueda libre en nombre, descripción, ciudad, departamento o dirección
- `lat` y `lng` *(opcionales en pareja)*: si se envían ambos, filtra negocios georreferenciados por radio Haversine
- `radius_km` *(opcional con `lat`/`lng`, default `25`, máx. `200`)*
- `only_verified` *(opcional, `1` o `0`, default `0`)*
- `only_re` *(opcional, `1` o `0`, default `0`)*: solo especialistas Royal Enfield
- `limit` *(opcional, default `100`, máx. `200`)*

### Ejemplo Request
`GET /api/places?city=Medell%C3%ADn&category=taller&q=Royal`

### Response `200 OK`
```json
{
  "ok": true,
  "query": {
    "lat": 5.0689,
    "lng": -75.5174,
    "radius_km": 30.0,
    "category": "workshop"
  },
  "count": 1,
  "places": [
    {
      "id": 10,
      "slug": "taller-eje-cafetero-re",
      "name": "Taller Moto Clásica Manizales",
      "category": "workshop",
      "description": "Mantenimiento preventivo y mecánica especializada Royal Enfield.",
      "address": "Cra 23 # 45-12",
      "city": "Manizales",
      "department": "Caldas",
      "country_code": "CO",
      "latitude": 5.07021,
      "longitude": -75.5138,
      "distance_km": 0.42,
      "phone": "+57 300 000 0000",
      "whatsapp": "+57 300 000 0000",
      "website_url": null,
      "instagram_handle": "@tallermotoclasica",
      "opening_hours": "Lun-Sáb 08:00-18:00",
      "is_royal_enfield_specialist": true,
      "is_verified_ally": true,
      "ally_tier": "verified",
      "benefit_summary": "10% de descuento en revisión de 5.000 km presentando Estela",
      "rating_avg": 4.9,
      "rating_count": 24
    }
  ]
}
```

---

## 7. `GET /api/brands` y `POST /api/brands` (Catálogo de Marcas)

Permite cargar el selector de marcas en la ficha de motocicleta y registrar nuevas marcas de forma colaborativa e idempotente.

### `GET /api/brands` — Response `200 OK`
```json
{
  "ok": true,
  "count": 22,
  "brands": [
    {
      "id": 1,
      "name": "AKT",
      "slug": "akt",
      "is_verified": true
    },
    {
      "id": 2,
      "name": "Royal Enfield",
      "slug": "royal-enfield",
      "is_verified": true
    }
  ]
}
```

### `POST /api/brands` — Request
```json
{
  "name": "zontes"
}
```

### `POST /api/brands` — Response `201 Created` (o `200 OK` si ya existía)
```json
{
  "ok": true,
  "created": true,
  "brand": {
    "id": 23,
    "name": "Zontes",
    "slug": "zontes",
    "is_verified": false
  }
}
```

---

## 8. `GET /api/divipola/departments` y `GET /api/divipola/municipalities` (Catálogo DIVIPOLA Colombia)

Provee departamentos y municipios oficiales DANE DIVIPOLA para filtros en cascada en el Directorio Motero.

### `GET /api/divipola/departments?only_with_places=1` — Response `200 OK`
```json
{
  "ok": true,
  "count": 11,
  "only_with_places": true,
  "departments": [
    {
      "code": "05",
      "name": "Antioquia",
      "slug": "antioquia",
      "places_count": 5
    }
  ]
}
```

### `GET /api/divipola/municipalities?department_code=66&only_with_places=1` — Response `200 OK`
```json
{
  "ok": true,
  "count": 1,
  "department_code": "66",
  "only_with_places": true,
  "municipalities": [
    {
      "code": "66682",
      "department_code": "66",
      "name": "Santa Rosa de Cabal",
      "slug": "santa-rosa-de-cabal",
      "places_count": 1
    }
  ]
}
```

---

## 9. `GET /api/ranking` y `POST /api/ranking/sync` (Ranking Comunitario v2)

Permite consultar el ranking comunitario por kilómetros acumulados (`total_km`), viaje récord (`longest_trip_km`) o desempeño mensual (`month_km`), con alcance `global`, por `department` o por `municipality` (DIVIPOLA).

### `GET /api/ranking` — Query params opcionales
- `scope`: `global` *(default)* | `department` | `municipality`
- `department_code`: código DIVIPOLA de 2 dígitos (obligatorio si `scope=department`)
- `municipality_code`: código DIVIPOLA de 5 dígitos (obligatorio si `scope=municipality`)
- `metric`: `total_km` *(default)* | `longest_trip_km` | `month_km`
- `period_month`: `YYYY-MM` (ej. `2026-12`; si se omite con `metric=month_km`, usa el mes actual UTC)
- `limit`: `1..100` *(default `20`)*

### `GET /api/ranking?scope=department&department_code=05&metric=total_km&limit=20` — Response `200 OK`
```json
{
  "ok": true,
  "server_time_utc": "2026-12-24T13:50:00Z",
  "query": {
    "scope": "department",
    "metric": "total_km",
    "department_code": "05",
    "municipality_code": null,
    "period_month": null,
    "limit": 20
  },
  "count": 1,
  "ranking": [
    {
      "rank": 1,
      "display_name": "JuanC · StormBlue",
      "brand": "Royal Enfield",
      "model_name": "Meteor 350",
      "municipality_code": "05001",
      "department_code": "05",
      "municipality_name": "Medellín",
      "department_name": "Antioquia",
      "total_km": 267.4,
      "longest_trip_km": 120.0,
      "month_km": 147.4,
      "total_trips": 6,
      "month_trips": 3,
      "period_month": "2026-12",
      "level_number": 3,
      "updated_at": "2026-12-24T13:45:00Z"
    }
  ]
}
```

### `POST /api/ranking/sync` — Request (upsert idempotente por `device_id`)
> Opcionalmente acepta `Authorization: Bearer <token>` para asociar `user_id` cuando el usuario haya iniciado sesión con Google Sign-In.

```json
{
  "device_id": "a7f23d90-9c44-4b2c-98a2-0f1234567890",
  "display_name": "JuanC · StormBlue",
  "department_code": "05",
  "municipality_code": "05001",
  "brand": "Royal Enfield",
  "model_name": "Meteor 350",
  "total_km": 267.4,
  "longest_trip_km": 120.0,
  "total_trips": 6,
  "month_km": 147.4,
  "month_trips": 3,
  "period_month": "2026-12",
  "level_number": 3
}
```

### `POST /api/ranking/sync` — Response `200 OK`
```json
{
  "ok": true,
  "server_time_utc": "2026-12-24T13:50:00Z",
  "global_rank_total_km": 1,
  "profile": {
    "display_name": "JuanC · StormBlue",
    "department_code": "05",
    "municipality_code": "05001",
    "brand": "Royal Enfield",
    "model_name": "Meteor 350",
    "total_km": 267.4,
    "longest_trip_km": 120.0,
    "total_trips": 6,
    "month_km": 147.4,
    "month_trips": 3,
    "period_month": "2026-12",
    "level_number": 3
  }
}
```
