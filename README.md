# Gestor de copias de impresoras para Windows

Aplicación gráfica desarrollada en PowerShell que permite guardar la configuración de las impresoras instaladas en un ordenador y restaurarla después de formatear o reinstalar Windows.

Está pensada especialmente para migraciones de **Windows 10 a Windows 11**, aunque también puede utilizarse para crear una copia preventiva de las impresoras de un equipo.

## Funciones principales

* Crear copias de seguridad desde una interfaz gráfica.
* Restaurar copias desde la misma aplicación.
* Guardar las impresoras y colas de impresión instaladas.
* Guardar los puertos TCP/IP y otros puertos administrados por Windows.
* Guardar los controladores de impresión.
* Exportar opcionalmente los controladores de terceros del equipo.
* Guardar la impresora predeterminada.
* Guardar configuraciones principales:

  * Tamaño del papel.
  * Impresión en color.
  * Impresión a doble cara.
  * Intercalado.
  * Número de páginas por hoja.
* Crear un inventario legible en formato CSV.
* Generar registros detallados de cada copia y restauración.
* Utilizar un método alternativo de restauración cuando PrintBRM no está disponible.
* Evitar la creación de impresoras duplicadas durante la restauración.

## Requisitos

* Windows 10 o Windows 11.
* PowerShell 5.1 o superior.
* Permisos de administrador.
* Servicio de cola de impresión de Windows disponible.
* Módulo `PrintManagement`, incluido normalmente en Windows.

El programa solicita automáticamente permisos de administrador al iniciarse.

## Archivos del proyecto

```
Gestor_Copia_Impresoras/
├── EJECUTAR_PROGRAMA.cmd
├── GestorImpresoras.ps1
├── LEEME.txt
└── Copias/
```

* `EJECUTAR_PROGRAMA.cmd`: inicia la aplicación.
* `GestorImpresoras.ps1`: contiene la interfaz gráfica y toda la lógica del programa.
* `LEEME.txt`: instrucciones básicas de utilización.
* `Copias`: almacena las copias de seguridad creadas.

## Crear una copia antes de formatear

1. Descarga o copia la carpeta completa del programa en el ordenador.
2. Ejecuta `EJECUTAR_PROGRAMA.cmd`.
3. Acepta la solicitud de permisos de administrador.
4. Mantén activada la opción de guardar controladores si deseas una copia más completa.
5. Pulsa **Crear copia ahora**.
6. Espera hasta que aparezca el mensaje indicando que la operación ha terminado.
7. Abre la carpeta `Copias` y comprueba que se ha creado una nueva carpeta.
8. Guarda la carpeta completa del programa en un disco USB o unidad externa.

No guardes solamente el archivo de exportación. Para poder utilizar todos los métodos de recuperación, conserva la carpeta completa del programa junto con la carpeta `Copias`.

## Restaurar después de instalar Windows

1. Copia la carpeta completa del programa desde el disco externo al nuevo Windows.
2. Ejecuta `EJECUTAR_PROGRAMA.cmd`.
3. Selecciona una de las copias disponibles.
4. Pulsa **Restaurar seleccionada**.
5. Espera hasta que finalice el proceso.
6. Reinicia Windows.
7. Vuelve a conectar físicamente las impresoras USB.
8. Imprime una página de prueba en cada impresora.

También es posible seleccionar manualmente una carpeta de copia mediante el botón **Restaurar otra carpeta**.

## Contenido de una copia

Cada copia se guarda en una carpeta con el nombre del ordenador y la fecha:

```
NOMBRE-EQUIPO_2026-07-24_10-30-00/
```

Una copia puede contener:

* `Impresoras.printerExport`: copia principal creada con PrintBRM.
* `Manifiesto.json`: información sobre el equipo, Windows y el resultado de la copia.
* `Registro_Copia.txt`: registro detallado de la operación.
* `SHA256_Impresoras.txt`: huella de verificación del archivo principal.
* `Inventario`: información alternativa sobre impresoras, puertos, controladores y configuraciones.
* `Controladores`: paquetes INF exportados mediante PnPUtil.

Dentro del inventario también se generan archivos CSV que permiten consultar fácilmente los nombres de las impresoras, los puertos y los controladores guardados.

## Métodos utilizados

### PrintBRM

El programa utiliza PrintBRM como sistema principal para migrar:

* Impresoras.
* Colas de impresión.
* Puertos.
* Controladores.
* Configuraciones compatibles con Windows.

### PnPUtil

Cuando la opción correspondiente está activada, el programa utiliza PnPUtil para exportar los paquetes de controladores de terceros instalados en el ordenador.

Durante la restauración, estos controladores se vuelven a registrar e instalar cuando son compatibles con la nueva versión de Windows.

### Restauración alternativa

Si PrintBRM no está disponible o el archivo principal no puede restaurarse, el programa intenta reconstruir las impresoras mediante PowerShell utilizando el inventario guardado.

Este método puede recrear:

* Puertos TCP/IP.
* Puertos locales compatibles.
* Controladores registrados en Windows.
* Impresoras locales.
* Impresoras compartidas o de red.
* Configuraciones principales de impresión.
* Impresora predeterminada.

## Comprobaciones antes de formatear

No formatees el ordenador hasta comprobar que la carpeta de copia contiene, como mínimo:

* `Manifiesto.json`.
* `Registro_Copia.txt`.
* La carpeta `Inventario`.

Siempre que PrintBRM esté disponible, también debe existir:

* `Impresoras.printerExport`.

Comprueba que `Impresoras.printerExport` tiene un tamaño superior a cero.

También es recomendable conservar los instaladores originales de las impresoras o descargarlos desde la página oficial del fabricante.

## Limitaciones

La restauración depende de la compatibilidad entre los controladores antiguos y la nueva instalación de Windows.

Pueden requerir instalación manual:

* Aplicaciones propias del fabricante.
* Funciones de escáner o fax.
* Libretas de direcciones.
* Códigos PIN.
* Credenciales de acceso.
* Complementos específicos.
* Contadores departamentales.
* Preferencias avanzadas del fabricante.
* Impresoras USB que todavía no hayan sido conectadas físicamente.

Los controladores muy antiguos podrían no ser compatibles con Windows 11. En ese caso, será necesario descargar un controlador actualizado desde la página oficial del fabricante.

La aplicación no modifica ni importa copias completas del Registro de Windows, reduciendo así el riesgo de dañar la instalación nueva.

## Seguridad

El programa necesita permisos de administrador porque Windows los exige para:

* Consultar determinadas configuraciones de impresión.
* Exportar controladores.
* Crear puertos.
* Instalar controladores.
* Restaurar impresoras.
* Reiniciar el servicio de cola de impresión.

Se recomienda revisar el código antes de ejecutarlo en entornos de producción.

## Recomendación final

Realiza siempre la copia y comprueba sus archivos antes de formatear.

Después de restaurar:

1. Reinicia Windows.
2. Conecta las impresoras USB.
3. Revisa los puertos y controladores.
4. Comprueba la impresora predeterminada.
5. Imprime una página de prueba.
6. Reinstala las aplicaciones oficiales del fabricante cuando sean necesarias.

## Estado del proyecto

Versión inicial funcional.

La utilidad debe probarse en cada entorno antes de utilizarla como único sistema de respaldo, ya que algunos modelos de impresora y controladores propietarios pueden necesitar pasos adicionales.
