@echo off
setlocal enabledelayedexpansion

:: ============================================================
::  CONFIGURACION
:: ============================================================
set PGDUMP_EXE="C:\Program Files\PostgreSQL\17\bin\pg_dump.exe"
set DB_URL=postgres://postgres:12345@localhost:5432/promerica_costarica_QA?sslmode=disable
set OUTPUT_DIR=%~dp0proyecto

echo.
echo ============================================================
echo   Inicializando extracción del repositorio con pg_dump
echo ============================================================
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0extract_repo.ps1" -DbUrl "%DB_URL%" -OutputDir "%OUTPUT_DIR%" -PgDumpExe %PGDUMP_EXE%
if %ERRORLEVEL% NEQ 0 (
    echo.
    echo [ERROR] Fallo durante la extracción con pg_dump.
    echo         Verifica la versión de pg_dump y la conexión a la BD.
    pause
    exit /b 1
)
echo.
echo ============================================================
echo   Proceso completado exitosamente
echo ============================================================
echo.
pause
