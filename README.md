# Extractor de repo PostgreSQL

Este proyecto es un extractor de esquema PostgreSQL que genera un repositorio de archivos SQL organizados por tipo de objeto.

## Qué hace

El programa principal es `extract_repo.ps1`.

A partir de una conexión PostgreSQL válida, el script:

1. Exporta el esquema completo de la base de datos usando `pg_dump -s`.
2. Limpia el dump eliminando comandos de `psql` que no son SQL estándar.
3. Divide el dump en bloques por objeto (`table`, `view`, `sequence`, `function`, `trigger`, `constraint`, etc.).
4. Crea carpetas de salida organizadas para cada tipo de objeto.
5. Clasifica constraints en archivos separados:
   - `constraints/pk.sql`
   - `constraints/uk.sql`
   - `constraints/ix.sql`
   - `constraints/fk.sql`
6. Genera un `all.bat` que puede cargar el repo resultante en una base de datos PostgreSQL usando variables de conexión.

## Requisitos

- Windows PowerShell
- `pg_dump` disponible en `PATH` o especificado con `-PgDumpExe`
- `psql` disponible para ejecutar el `all.bat`
- Acceso a la base de datos PostgreSQL que se quiere extraer

## Cómo usar

Ejecutar el script desde PowerShell pasando la URL de conexión y el directorio de salida:

```powershell
.\\extract_repo.ps1 -DbUrl "postgres://usuario:password@host:puerto/base_datos?sslmode=disable" -OutputDir "C:\ruta\al\repo"
```

Opcionalmente se puede especificar el ejecutable `pg_dump`:

```powershell
.\\extract_repo.ps1 -DbUrl "postgres://usuario:password@host:puerto/base_datos?sslmode=disable" -OutputDir "C:\ruta\al\repo" -PgDumpExe "C:\ruta\a\pg_dump.exe"
```

### Ejemplo de `DbUrl`

```text
postgres://postgres:MiPassword@localhost:5432/mi_base?sslmode=disable
```

## Qué genera

Dentro de `OutputDir` el script crea:

- `tables/tablas.sql`
- `sequences/sequences.sql`
- `sequences/sequence_defaults.sql`
- `functions/*.sql`
- `functions/maintenance/*.sql`
- `functions/utils/*.sql`
- `procedures/*.sql`
- `triggers/*.sql`
- `constraints/pk.sql`
- `constraints/uk.sql`
- `constraints/ix.sql`
- `constraints/fk.sql`
- `migrations/metadata.sql`
- `update_sequences.sql`
- `data/` (si hay archivos de datos generados)
- `all.bat`

## Cómo funciona internamente

### 1. Parseo de conexión

La función `Parse-PostgresUrl` recibe la URL de conexión y extrae:

- `Host`
- `Port`
- `Database`
- `User`
- `Password`
- `SSLMode`

El script acepta tanto `postgres://` como `postgresql://`.

### 2. Exportar esquema

Se ejecuta `pg_dump -s` con los parámetros extraídos.

Si la contraseña está presente, se coloca en la variable de entorno `PGPASSWORD` antes de ejecutar `pg_dump`.

### 3. Limpiar el dump

Se descartan líneas que comienzan con `\`, porque son comandos de `psql` y no deben incluirse en los archivos SQL finales.

### 4. Clasificar bloques

El dump se separa en bloques usando el comentario `-- Name:` que produce `pg_dump`.

Para cada bloque se determina el tipo de objeto y se guarda en la carpeta correspondiente.

- `table` y `view` van a `tables/tablas.sql`
- `sequence` va a `sequences/sequences.sql`
- `index` se guarda en `constraints/ix.sql`
- `constraint` puede ir a `pk.sql`, `fk.sql`, `uk.sql` o `ix.sql` según su contenido
- `function`, `procedure` y `trigger` se guardan en carpetas específicas
- `schema`, `comment`, `extension` y `acl` se guardan en `migrations/metadata.sql`

### 5. Funciones y triggers

Cuando el script detecta una función que devuelve `TRIGGER`, la guarda y, si existe un trigger que la utiliza, une la función y el trigger en un solo archivo dentro de `triggers/`.

### 6. Generación de `all.bat`

Al final, el script crea un archivo `all.bat` en el directorio de salida.

Ese `.bat` contiene variables de conexión en el inicio:

- `PGPASSWORD`
- `PGUSER`
- `PGHOST`
- `PGPORT`
- `DBNAME`

Y luego ejecuta `psql` sobre cada archivo SQL generado en el orden correcto:

1. `migrations/metadata.sql`
2. `sequences/sequences.sql`
3. `tables/tablas.sql`
4. `sequences/sequence_defaults.sql`
5. datos (`data/*.sql`)
6. `constraints/pk.sql`
7. `constraints/uk.sql`
8. `constraints/ix.sql`
9. `constraints/fk.sql`
10. `update_sequences.sql`
11. `functions/*.sql`
12. `functions/maintenance/*.sql`
13. `triggers/*.sql`

Esto permite cargar el repositorio generado en una base de datos limpia sin depender de una base quemada.

## Qué debe revisar el usuario

- Que `pg_dump` y `psql` estén instalados y accesibles
- Que la URL de conexión sea correcta
- Que la base de datos exista y sea accesible desde la máquina donde se ejecuta el script
- Que el directorio de salida tenga permisos de escritura

## Limitaciones actuales

- El script no genera un front-end gráfico.
- El script no realiza validación exhaustiva de cada bloque SQL.
- El orden de carga en `all.bat` es el diseñado para constraints y objetos comunes, pero puede necesitar ajustes para esquemas muy complejos.

## Consejo de uso

1. Probar primero con una base de datos de desarrollo.
2. Revisar los archivos generados en las carpetas antes de ejecutar `all.bat` en producción.
3. Si necesitas cambiar el orden de carga, editar `all.bat` manualmente.

---

Este README explica cómo funciona el extractor de esquema y cómo usarlo paso a paso. Si querés, también puedo generar una versión más corta para equipos o un `USAGE.md` separado.