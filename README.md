# Claude Uso

App de barra de menús para macOS que muestra cuánto llevas gastado de tu plan de Claude (Pro o Max) en dos gráficas circulares: la **sesión de 5 horas** y el **límite semanal**.

<p align="center">
  <img src="docs/panel-claro.png" alt="Panel de Claude Uso en modo claro" width="420">
  &nbsp;
  <img src="docs/panel-oscuro.png" alt="Panel de Claude Uso en modo oscuro" width="420">
</p>

En la barra de menús ves los dos porcentajes de un vistazo:

<p align="center">
  <img src="docs/barra-menus.png" alt="Indicador en la barra de menús" width="340">
</p>

> Las imágenes son una recreación de la interfaz con datos de ejemplo.

## Qué hace

- **Dos gráficas circulares**: sesión (ventana móvil de 5 h) y semanal (ventana de 7 días).
- **Colores según el uso**: verde por debajo del 50 %, naranja hasta el 80 % y rojo a partir de ahí.
- **Hora de reinicio** de cada límite y cuánto falta para que llegue.
- **Casi en tiempo real**: se actualiza cada 60 s, al abrir el panel y al despertar el Mac.
- **Arranque automático** al iniciar sesión, con un interruptor en el panel para desactivarlo.
- **Respeta los límites del servidor**: si recibe un 429, espera 3 minutos antes de volver a consultar.
- **Sin dependencias**: un solo archivo Swift con SwiftUI.

## Requisitos

- macOS 13 (Ventura) o posterior.
- Command Line Tools de Xcode: `xcode-select --install`
- [Claude Code](https://docs.claude.com/en/docs/claude-code/overview) instalado y con sesión iniciada con tu cuenta Pro o Max. Ejecuta `claude` una vez en la Terminal. La app reutiliza esa sesión.

## Instalación

```bash
git clone https://github.com/TU_USUARIO/claude-uso.git
cd claude-uso
./build.sh
```

El script compila la app, la copia a `/Applications` (o a `~/Applications` si no tienes permisos) y la abre.

La primera vez, macOS te preguntará si `security` puede acceder al elemento del Llavero **«Claude Code-credentials»**. Escribe la contraseña de tu Mac y pulsa **Permitir siempre**.

Si solo quieres compilar sin instalar:

```bash
./build.sh --no-install
```

## Cómo funciona

1. Lee el token OAuth que Claude Code guarda en el Llavero de macOS. Si no lo encuentra ahí, lo busca en `~/.claude/.credentials.json`.
2. Consulta `https://api.anthropic.com/api/oauth/usage`, el mismo endpoint que usa el comando `/usage` de Claude Code.
3. Muestra `five_hour.utilization` y `seven_day.utilization` con sus horas de reinicio.

El token solo se mantiene en memoria durante la petición. Nunca se escribe en disco ni se envía a ningún otro sitio.

## Problemas frecuentes

| Mensaje | Solución |
|---|---|
| «No encuentro tu sesión de Claude Code» | Instala Claude Code y ejecuta `claude` para iniciar sesión. |
| «La sesión ha caducado» | Ejecuta `claude` un momento para que renueve el token y pulsa ⟳. |
| «Demasiadas consultas seguidas» | Espera unos minutos. La app reintenta sola. |
| No arranca al iniciar sesión | Comprueba que está en `/Applications` y apruébala en Ajustes del Sistema → General → Ítems de inicio. |

## Personalizar

Para cambiar el intervalo de actualización, edita esta línea de `ClaudeUso.swift`:

```swift
static let interval: TimeInterval = 60
```

No conviene bajar de 30 s.

## Aviso

Proyecto no oficial, sin relación con Anthropic. Usa un endpoint interno que no está documentado públicamente y que puede cambiar o dejar de funcionar en cualquier momento. «Claude» es una marca de Anthropic.

## Licencia

[MIT](LICENSE)
