# Mac Apps Uninstaller

<img src="Resources/Icon/icon-1024.png" width="128" alt="Icono de Mac Apps Uninstaller">

App nativa para macOS (SwiftUI) que desinstala aplicaciones **junto con los archivos que dejan regados por el sistema**: preferencias, cachés, contenedores, logs, agentes de inicio, daemons, recibos de instalación y archivos instalados fuera de la app.

Es un proyecto de uso personal: no está en la Mac App Store y se firma localmente.

## Qué hace

- **Lista tus apps** de `/Applications` y `~/Applications` con icono, versión, tamaño, buscador y orden por nombre o tamaño. Las apps del sistema (Safari, etc.) quedan protegidas.
- **Encuentra los restos** de cada app en `~/Library`, `/Library`, `/private/var/folders`, recibos de paquetes (`pkgutil`) y carpetas ocultas de tu carpeta de inicio.
  - **Coincidencias exactas** (mismo bundle ID o nombre): marcadas por defecto.
  - **Posibles coincidencias** (nombres parecidos, carpetas del fabricante, archivos de paquetes): se muestran **desmarcadas**, para no borrar cosas compartidas.
- **Desinstala** a la Papelera (por defecto) o de forma permanente.
  - Cierra la app si está abierta.
  - Detiene agentes y daemons (`launchctl bootout`) antes de borrarlos.
  - Para lo que pertenece al sistema pide **una sola vez** la contraseña de administrador.
  - Si la app no se puede borrar, no toca nada más.
- **Varias apps a la vez** (⌘-clic o ⇧-clic).
- **Arrastrar y soltar** `.app` desde Finder.
- **Historial** de desinstalaciones (⌘Y).

## Requisitos

- macOS 15 o posterior, Apple Silicon.
- Xcode (o sus herramientas de línea de comandos) con Swift 6.

## Compilar e instalar

```bash
# Compila y copia la app a /Applications (reemplaza la versión anterior)
./scripts/install.sh

# Solo compilar: deja la app en build/
./scripts/build-app.sh
```

La primera vez conviene darle **Acceso total al disco** en *Ajustes del Sistema → Privacidad y seguridad*, para que encuentre todos los restos. Como la firma es local, macOS puede volver a pedirlo después de recompilar.

## Pruebas

```bash
swift test   # pruebas del script de administrador, sin necesitar contraseña
```

Apps falsas para probar sin tocar apps reales:

```bash
./scripts/make-test-app.sh [Nombre]       # app de usuario con restos falsos
./scripts/make-system-test-app.sh         # app "del sistema": .pkg, daemon, /usr/local/bin (pide sudo)
```

Herramientas de terminal (útiles para depurar):

```bash
APP="build/Mac Apps Uninstaller.app/Contents/MacOS/MacAppsUninstaller"
"$APP" --leftovers /Applications/Docker.app                 # lista los restos que encuentra
"$APP" --uninstall ~/Applications/TestAlpha.app --dry-run   # muestra el plan sin borrar nada
```

## Estructura

| Carpeta | Contenido |
|---|---|
| `Sources/MacAppsUninstaller/Services` | Escaneo de apps, búsqueda de restos, desinstalación, paso de administrador, historial |
| `Sources/MacAppsUninstaller/Views` | Interfaz SwiftUI |
| `Tests/` | Pruebas del script de administrador |
| `scripts/` | Compilar, instalar, generar el icono y crear apps de prueba |
| `Resources/` | `Info.plist` e icono |

El icono se genera con código: `scripts/make-icon.swift`, y `scripts/make-icns.sh` produce todos los tamaños.
