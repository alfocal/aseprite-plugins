# References

Ventanas flotantes con imágenes de referencia mientras dibujas. Puedes tener
todas las que quieras a la vez, pegadas del portapapeles o cargadas de un
fichero. No modifican el sprite: no añaden capas ni pasos de deshacer.

## Uso

Está en *View > References*; para asignarle atajos, ve a
*Edit > Keyboard Shortcuts* y busca "Reference".

- **Paste as Reference:** abre una ventana nueva con la imagen del portapapeles.
- **New Reference:** abre una ventana vacía, con botones para pegar o para elegir
  un fichero (de un fichero con varios frames se usa el primero).
- **Show References:** oculta o muestra todas las ventanas, sin perderlas.

**Cmd+V** (Ctrl+V en Windows y Linux) pega en una referencia en vez de en el sprite
si el puntero está sobre una de sus ventanas, o si hay una ventana vacía esperando
imagen. Se abre en una ventana nueva, salvo que sea esa vacía. En cualquier otro
caso pega en el sprite, como siempre.

**Cerrar una ventana** con su botón (X) **borra esa referencia**. Para quitarlas
de en medio sin perderlas, usa *Show References*.

## En cada ventana

- **Rueda:** zoom hacia el puntero. El título muestra el nombre y el zoom. Por
  encima del 100 % el zoom es entero, para que el pixel art se vea nítido.
- **Arrastrar:** mueve la imagen.
- **Fit** (esquinas): muestra la imagen entera y la mantiene ajustada aunque
  redimensiones la ventana. Alejar el zoom al máximo hace lo mismo con las
  imágenes grandes.
- **Cuentagotas** (botón, o **Alt** sin activarlo): clic izquierdo para el color de
  primer plano y derecho para el de fondo.

## Dónde se guardan

Las referencias son de cada sprite: las ventanas cambian al cambiar de pestaña y se
guardan en un fichero junto al sprite, `<título>.references`, con sus imágenes,
posición, tamaño y zoom. Al abrir el sprite vuelven a aparecer.

- Se guardan solas. Si el sprite aún no se ha guardado nunca, se quedan en memoria
  hasta que lo guardes.
- *Save As* crea una copia para el fichero nuevo; el antiguo conserva la suya.
- `arte.aseprite` y `arte.png` en la misma carpeta comparten referencias.
- Mover el sprite a otra carpeta sin su `.references` las deja atrás. Si quieres
  compartirlas o guardarlas, copia ese fichero también.
- Al quitar la última referencia se borra el fichero.

El fichero guarda los píxeles sin comprimir (4 bytes por píxel), así que puede
ocupar bastante: una imagen de 2048×1536 son unos 12,6 MB. Por eso las imágenes de
más de 2048 píxeles de lado se reducen al añadirlas.

## Permisos

Aseprite pregunta antes de que un script lea el portapapeles o use ficheros. La
primera vez, permítelo y marca *Don't show this specific alert again for this
script*; si no, volverá a preguntar cada vez.

Para empaquetar: `./build.sh` genera `dist/references.aseprite-extension`.
