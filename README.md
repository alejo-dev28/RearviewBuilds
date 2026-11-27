# Rearview Builds y publicador

Herramienta Windows para convertir una carpeta compilada de Unity en una actualizacion del juego para Bytepunk Client.

## Uso con ventana

1. Una sola vez, instala GitHub CLI: `winget install --id GitHub.cli`.
2. Abre una terminal nueva y ejecuta `gh auth login`. La cuenta necesita escritura en `alejo-dev28/RearviewBuilds`.
3. Haz doble clic en `Publicar-Actualizacion.cmd`.
4. Selecciona la carpeta que contiene `Rearview.exe`, `Rearview_Data` y las DLL del build Windows. Termina de compilar y cierra el juego antes de empaquetar.
5. Pulsa `Publicar actualizacion`. La carpeta seleccionada se recuerda para la proxima vez; si el build esta en Escritorio\Rearview se propone automaticamente.
6. La version se calcula a partir de las versiones y borradores existentes en GitHub. Puedes escribir una version manualmente y agregar notas si lo deseas. La preparacion local sigue disponible mediante la terminal.

No requiere Python. Funciona con Windows PowerShell 5.1 y Windows Forms. Mantiene la ventana disponible durante la compresion/subida. La carpeta elegida se incluye completa, incluidos archivos ocultos: elige solo el build distribuible.

Al abrir la ventana, si un publicador anterior sigue ejecutandose en este equipo, muestra su registro y desactiva el boton hasta que termine. Puedes cerrar la ventana y abrirla de nuevo para consultar el estado. Las nuevas subidas muestran porcentaje de bytes enviados y velocidad media aproximadamente cada cinco segundos. El 100 % indica que se enviaron los datos; espera la confirmacion de GitHub y el mensaje PUBLICADO antes de darla por terminada. Ante fallos, la herramienta comprueba el borrador y reintenta hasta cinco veces, sin duplicar un archivo confirmado. Si no puede comprobar su estado o persiste el error, conserva el borrador y muestra el problema.

Al publicar correctamente, el publicador muestra una notificacion de Windows con la version publicada, incluso si cerraste la ventana mientras continuaba la subida. La visibilidad depende de la configuracion de notificaciones de Windows.

Durante la subida, `Cancelar y reintentar` detiene el intento activo y reutiliza el paquete preparado. Comprueba la version, el SHA-256 y los archivos del borrador antes de subir lo que falte; no sobrescribe archivos distintos. El aviso de Windows tambien funciona al completar este reintento. Si el publicador esta creando o activando la release, espera a que termine esa etapa.

## Que publica

- `Rearview-vVERSION-windows.zip`: build completa para establecer una version base.
- `Rearview-vVERSION-delta.zip`: archivos nuevos o modificados respecto de la base.
- `latest.json`: manifiesto de la base para launchers anteriores.
- `incremental.json`: version actual, direcciones, hashes e inventario completo para el launcher compatible.
- `release-notes.md`: las notas escritas.

Los archivos se guardan en `publisher-output/` (ignorado por Git). El ZIP se sube como asset de GitHub Releases; no entra en el historial de Git. Los antiguos `versions/`, `manifests/` y `latest.json` del repositorio quedan como historial y no se actualizan con este flujo.

La herramienta valida acceso, repositorio publico, version no repetida y version mayor que la release Latest si usa formato numerico. Sube los assets en un borrador y solo lo publica como Latest al terminar. Si falla, consulta el log: puede quedar un borrador o una publicacion cuyo resultado no pudo confirmarse por red. Revisa Releases antes de reintentar; no sobrescribe versiones existentes. Elimina solo un borrador incompleto si deseas repetir esa version.

Limite: cada ZIP debe ser menor de 2 GiB. El publicador no compila Unity.

Para releases posteriores a una build base, el publicador conserva la base en `publisher-output/base-cache/` y sube un parche acumulado con los archivos nuevos o modificados respecto a ella. El manifiesto incluye el inventario y los hashes de la version final. El launcher compatible reutiliza los archivos instalados y verifica el resultado; para instalar desde cero descarga primero la base y despues el parche. Si se elimina la cache, el publicador vuelve a descargar y verificar la base una vez. Como el parche es acumulado, puede incluir archivos que cambiaron en versiones anteriores desde la base. Los launchers sin soporte incremental permanecen en la version base hasta actualizarse.

Si cambio la mitad o mas del build respecto a la base (por ejemplo al pasar de Mono a IL2CPP), el publicador convierte esa version en una nueva base: sube la build completa y, ademas, un parche calculado contra la version anterior, para que los jugadores que ya la tienen solo descarguen lo que cambio. Las versiones siguientes comparan contra esta nueva base. Para forzarlo desde la terminal, agrega `-NewBase`.

## Conexion con el launcher

El codigo del launcher en `../BytepunkClient/src/main.cpp` consulta:

```text
https://github.com/alejo-dev28/RearviewBuilds/releases/latest/download/latest.json
```

Debes distribuir una compilacion del launcher que incluya esta URL. Los launchers antiguos que apuntan a `Crimson-dv` no migran automaticamente. Para probar sin recompilar un launcher existente:

```powershell
& '.\Bytepunk Client.exe' --manifest 'https://github.com/alejo-dev28/RearviewBuilds/releases/latest/download/latest.json'
```

Ese enlace empieza a funcionar despues de la primera publicacion completa. El launcher consulta la version al abrir/comprobar actualizaciones, descarga al instalar/actualizar y verifica el SHA-256. Un launcher ya abierto puede necesitar reiniciarse para volver a consultar el manifiesto. No se instala nada en segundo plano por el simple hecho de publicar.

## Web y notas

`play-rearview` distribuye el instalador del launcher. No necesita cambiar para cada version del juego. Su enlace actual apunta a `Crimson-dv/BytepunkClientRealesed`: revisalo cuando publiques el nuevo instalador.

Las noticias del launcher y la pagina de Novedades salen de `play-rearview/changelog.json` (el feed `patch-notes.json` se genera a partir de el).

### Registro de cambios automatico

1. Mientras se trabaja en el juego, cada cambio visible para el jugador se anota en `../Rearview/CHANGELOG-pendiente.json` (tipo, grupo y texto en es/en/ja). Las reglas estan en `../Rearview/CLAUDE.md`.
2. Si dejas vacias las notas al publicar, se generan a partir de ese registro.
3. Cuando la build queda publicada, el publicador ejecuta `play-rearview/tools/add-release.js`: anade la version con su fecha a `changelog.json`, regenera `patch-notes.json`, hace commit y push en `play-rearview` y vacia el registro pendiente. GitHub Pages actualiza la web en 1-2 minutos y el launcher la muestra al abrirse.

Necesita Node.js y que `Rearview` y `play-rearview` esten junto a esta carpeta (o pasar `-PendingChangelog` y `-WebsiteDirectory`). Si el registro esta vacio, la web no cambia. Si falla este paso, la build sigue publicada, el registro se conserva y el log indica el problema. Se puede repetir a mano:

```powershell
node ..\play-rearview\tools\add-release.js --pending ..\Rearview\CHANGELOG-pendiente.json --version 0.9.31 --clear
```

Despues haz commit y push de `changelog.json` y `patch-notes.json` en `play-rearview`. Usa `-SkipChangelog` para publicar sin tocar la web.

## Uso por terminal

```powershell
# Preparar localmente
.\tools\publish-build.ps1 -Version 0.8.7 -BuildDirectory 'D:\Builds\Rearview' -NotesFile '.\notas.md'
# Preparar y publicar
.\tools\publish-build.ps1 -Version 0.8.7 -BuildDirectory 'D:\Builds\Rearview' -NotesFile '.\notas.md' -Publish
```

Parametros opcionales: `-Repository propietario/repositorio`, `-Executable Rearview.exe`, `-OutputDirectory D:\Paquetes`. La salida debe estar fuera del build.

## Pruebas

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\tests\test-publisher.ps1
```

Usa un build ficticio y GitHub simulado. Comprueba ZIP, archivos ocultos, SHA-256, notas, URL, validaciones, orden de activacion y fallo de subida. No sube archivos reales.
