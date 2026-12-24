program ExtraerSysmac;

{$APPTYPE CONSOLE}

{$IFNDEF FPC}
  {$R *.res}
{$ENDIF}

uses
  SysUtils,
  StrUtils,
  Classes,
{$IFNDEF FPC}
  System.Diagnostics,
{$ENDIF}
  uSysmacExtractor in 'uSysmacExtractor.pas';

var
  ModoSilencioso: Boolean;   // FPC: global para que lo use LogConsola

// ===========================================================================
// LOG (procedimiento normal: FPC no soporta procedimientos anonimos)
// ===========================================================================

procedure LogConsola(const Msg: string);   // FPC
begin
  if not ModoSilencioso then
    Writeln(Msg);
end;

// ===========================================================================
// AYUDA
// ===========================================================================

procedure MostrarAyuda;
begin
  Writeln('Uso: ExtraerSysmac <archivo.smc2> [opciones]');
  Writeln;
  Writeln('Opciones:');
  Writeln(' -o <carpeta> Carpeta de salida (defecto: misma del .smc2)');
  Writeln(' -no-csv No generar Variables_Sysmac.csv');
  Writeln(' -no-code No generar Codigo_Fuente_Completo.txt');
  Writeln(' -no-dut No generar Estructuras_Datos.txt');
  Writeln(' -no-io No generar Mapa_IO_Hardware.txt/csv');
  Writeln(' -no-pou No generar Estructura_POUs.txt');
  Writeln(' -no-fb No generar Conexiones_FB.txt');
  Writeln(' -no-plc No generar Configuracion_PLC.txt');
  Writeln(' -solo-csv Generar solo Variables_Sysmac.csv');
  Writeln(' -solo-code Generar solo Codigo_Fuente_Completo.txt');
  Writeln(' -solo-pou Generar solo Estructura_POUs.txt');
  Writeln(' -q Modo silencioso (solo errores y resumen)');
  Writeln(' -h, --help Mostrar esta ayuda');
  Writeln;
  Writeln('Ficheros generados (por defecto todos):');
  Writeln(' Variables_Sysmac.csv Variables con scope, retentiva, valor inicial');
  Writeln(' Codigo_Fuente_Completo.txt Codigo ST con declaraciones IEC 61131-3');
  Writeln(' Estructuras_Datos.txt Estructuras DUT/STRUCT');
  Writeln(' Mapa_IO_Hardware.txt Mapa de E/S fisicas (texto)');
  Writeln(' Mapa_IO_Hardware.csv Mapa de E/S fisicas (CSV)');
  Writeln(' Estructura_POUs.txt Arbol de POUs con variables locales');
  Writeln(' Conexiones_FB.txt Conexiones de FBs en Ladder');
  Writeln(' Configuracion_PLC.txt Hardware, red y tarea');
  Writeln;
  Writeln('Ejemplos:');
  Writeln(' ExtraerSysmac MiProyecto.smc2');
  Writeln(' ExtraerSysmac MiProyecto.smc2 -o C:\Salida');
  Writeln(' ExtraerSysmac MiProyecto.smc2 -no-io -no-fb');
  Writeln(' ExtraerSysmac MiProyecto.smc2 -solo-csv');
  Writeln(' ExtraerSysmac MiProyecto.smc2 -solo-code -o D:\Docs');
end;

// ===========================================================================
// APLICAR MODO "SOLO": desactiva todo excepto el indicado
// ===========================================================================

procedure AplicarModoSolo(var Opciones: TOpcionesExtraccion; const Modo: string);
begin
  Opciones.GenVariablesCSV := False;
  Opciones.GenCodigoFuente := False;
  Opciones.GenEstructurasDatos := False;
  Opciones.GenMapaIO_TXT := False;
  Opciones.GenMapaIO_CSV := False;
  Opciones.GenEstructuraPOUs := False;
  Opciones.GenConexionesFB := False;
  Opciones.GenConfigPLC := False;

  if SameText(Modo, 'csv') then Opciones.GenVariablesCSV := True
  else if SameText(Modo, 'code') then Opciones.GenCodigoFuente := True
  else if SameText(Modo, 'pou') then Opciones.GenEstructuraPOUs := True;
end;

// ===========================================================================
// MAIN
// ===========================================================================

var
  ArchivoEntrada, CarpetaSalida, Param: string;
  Opciones: TOpcionesExtraccion;
  Resultado: TResultadoExtraccion;
{$IFDEF FPC}
  T0: QWord;                 // FPC
{$ELSE}
  Cronometro: TStopwatch;
{$ENDIF}
  Segundos: Double;
  I: Integer;
begin
  try
    Writeln;
    Writeln(' ExtraerSysmac v2.1');
    Writeln(' Extractor de proyectos Sysmac Studio (.smc2)');
    Writeln(' Resolucion OEM determinista + Interfaces compiladas');
    Writeln(' ' + StringOfChar('=', 55));
    Writeln;

    // --- Sin parametros: mostrar ayuda ---
    if ParamCount < 1 then
    begin
      MostrarAyuda;
      Exit;
    end;

    // --- Parsear parametros ---
    ArchivoEntrada := '';
    CarpetaSalida := '';
    Opciones := OpcionesTodas;
    ModoSilencioso := False;

    I := 1;
    while I <= ParamCount do
    begin
      Param := ParamStr(I);

      if SameText(Param, '-h') or SameText(Param, '--help') or
         SameText(Param, '/?') then
      begin
        MostrarAyuda;
        Exit;
      end
      else if SameText(Param, '-o') then
      begin
        Inc(I);
        if I <= ParamCount then
          CarpetaSalida := IncludeTrailingPathDelimiter(ParamStr(I))
        else
        begin
          Writeln('ERROR: -o requiere una carpeta de destino');
          ExitCode := 1;
          Exit;
   
