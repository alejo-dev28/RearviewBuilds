# Rearview Builds

Repositorio de distribucion para las versiones publicas de Rearview.

## Descargas

Los builds del juego se guardan dentro de `versions/`, separados por version y plataforma. El archivo `latest.json` apunta a la version actual para que una web, launcher o el propio juego puedan encontrar la descarga.

- Ultima version: `latest.json`
- Builds descargables: `versions/`
- Manifiestos por version: `manifests/`
- Notas de cambios: `changelogs/`

## Estructura

```text
RearviewBuilds/
├─ README.md
├─ latest.json
├─ versions/
│  └─ v0.8.6/
│     ├─ windows/
│     │  └─ Rearview-v0.8.6-windows.zip
│     ├─ linux/
│     └─ mac/
├─ changelogs/
│  └─ v0.8.6.md
├─ manifests/
│  └─ v0.8.6.json
└─ tools/
   └─ publish-build.ps1
```

## Donde poner el ZIP

Para la version actual `0.8.6`, pon el build de Windows aqui:

```text
versions/v0.8.6/windows/Rearview-v0.8.6-windows.zip
```

## Flujo recomendado

1. Compila el juego desde Unity.
2. Comprime el build como `.zip`.
3. Pon el `.zip` en la carpeta de su version y plataforma.
4. Actualiza `latest.json`, `manifests/vX.Y.Z.json` y `changelogs/vX.Y.Z.md`.
5. Haz commit y push del repositorio.

## Convencion de nombres

```text
Rearview-v0.8.6-windows.zip
Rearview-v0.8.6-linux.zip
Rearview-v0.8.6-mac.zip
```
