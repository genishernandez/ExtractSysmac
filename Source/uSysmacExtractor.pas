unit uSysmacExtractor;

// ===========================================================================
// Version compatible con Delphi y Free Pascal (FPC 3.2.x, modo Delphi).
//
// Cambios respecto a la version solo-Delphi:
//  - System.Zip               -> zipper (TUnZipper), tras la clase TZipLector
//  - System.RegularExpressions-> RegExpr (TRegExpr), tras la clase TRx
//  - System.JSON              -> mini parser JSON propio (TJNode / TJParser)
//  - reference to procedure   -> procedure normal en FPC
//  - TArray<T>, ToArray, Split, string.Join, TComparer, WriteBOM, TEncoding
//    -> equivalentes sin dependencias de Delphi
// En FPC los textos se tratan como bytes UTF-8 sin convertir (lectura y
// escritura sin perdida); en Delphi se mantiene TEncoding.UTF8.
// ===========================================================================

{$IFDEF FPC}
  {$mode delphi}
  {$H+}
{$ENDIF}

interface

uses
  SysUtils, Classes;

type
{$IFDEF FPC}
  TLogCallback = procedure(const Msg: string);
  TProgressCallback = procedure(Porcentaje: Integer);
{$ELSE}
  TLogCallback = reference to procedure(const Msg: string);
  TProgressCallback = reference to procedure(Porcentaje: Integer);
{$ENDIF}

  TTextos = array of string;

  TVarSysmac = record
    Variable, Tipo, DireccionRaw, Puerto, RW, Comentario, Grupo, Scope: string;
    Retentiva, ReadOnly: Boolean;
    ValorInicial: string;
    Orden: Integer;
  end;

  TPOUVar = record
    Nombre, Tipo, Scope, Comentario: string;
    Retentiva, ReadOnly: Boolean;
    ValorInicial: string;
    Orden: Integer;
  end;

  TPOUVarArray = array of TPOUVar;

  TPOUInfo = record
    Nombre, TipoPOU: string;
    Variables: TPOUVarArray;
    Codigo: string;
    Secciones: TTextos;
    InterfazCompilada: string;
  end;

  TFBConexion = record
    NombreFB, Instancia, SeccionOrigen: string;
    PinNombre, Direccion, TipoPin, VarConectada: string;
  end;

  TPLCConfig = record
    Modelo, Version, IP, Mascara, Gateway: string;
    TaskPeriodo, TaskPrioridad, CycleOverrun, Timeout: string;
    Autor, FechaCreacion, FechaModificacion, Idioma, ProgramaAsociado: string;
    CompileVersion: string;
  end;

  TIOCategoria = (catDI, catDO, catAI, catAO, catMem);

  TIOPoint = record
    Variable, Tipo: string;
    Categoria: TIOCategoria;
    Bus, Ubicacion, Slot, CanalBit, DireccionFull, Comentario: string;
    OrdenFisico: Integer;
  end;

  TDUTMember = record
    Nombre, Tipo, OffsetChannel, OffsetBit, Comentario: string;
  end;

  TDUTMemberArray = array of TDUTMember;

  TDUTInfo = record
    Nombre, OffsetType: string;
    Miembros: TDUTMemberArray;
  end;

  TOEMEntry = record
    POUNombre, POUTipo, Rol, SeccionNombre: string;
  end;

  TOpcionesExtraccion = record
    GenVariablesCSV: Boolean;
    GenCodigoFuente: Boolean;
    GenEstructurasDatos: Boolean;
    GenMapaIO_TXT: Boolean;
    GenMapaIO_CSV: Boolean;
    GenEstructuraPOUs: Boolean;
    GenConexionesFB: Boolean;
    GenConfigPLC: Boolean;
  end;

  TResultadoExtraccion = record
    NumVariables, NumDUTs, NumIO, NumPOUs, NumConexiones, NumInterfaces: Integer;
    FicherosGenerados: TStringList;
    Config: TPLCConfig;
    Exito: Boolean;
    MensajeError: string;
  end;

function OpcionesTodas: TOpcionesExtraccion;

procedure ExtraerDatosSysmac(const ArchivoSmc2, CarpetaSalida: string; Opciones: TOpcionesExtraccion; var Resultado: TResultadoExtraccion; LogCB: TLogCallback; ProgCB:
  TProgressCallback);

implementation

uses
  StrUtils,
{$IFDEF FPC}
  Generics.Collections, zipper, RegExpr;
{$ELSE}
  System.Generics.Collections, System.Zip, System.RegularExpressions;
{$ENDIF}

// ===========================================================================
// REGEX: envoltorio comun (Delphi: TRegEx / FPC: TRegExpr)
// ===========================================================================

type
  TRx = class
  private
{$IFDEF FPC}
    FRE: TRegExpr;
    FOk: Boolean;
{$ELSE}
    FM: TMatch;
{$ENDIF}
  public
    constructor Create(const Patron, Texto: string; IgnoreCase, SingleLine: Boolean);
    destructor Destroy; override;
    function Success: Boolean;
    function Group(N: Integer): string;
    procedure Next;
  end;

{$IFDEF FPC}

constructor TRx.Create(const Patron, Texto: string; IgnoreCase, SingleLine: Boolean);
begin
  inherited Create;
  FRE := TRegExpr.Create;
  FRE.ModifierI := IgnoreCase;
  FRE.ModifierS := SingleLine;
  FRE.Expression := Patron;
  FOk := FRE.Exec(Texto);
end;

destructor TRx.Destroy;
begin
  FRE.Free;
  inherited Destroy;
end;

function TRx.Success: Boolean;
begin
  Result := FOk;
end;

function TRx.Group(N: Integer): string;
begin
  if FOk and (N >= 0) and (N < 10) then
    Result := FRE.Match[N]
  else
    Result := '';
end;

procedure TRx.Next;
begin
  if FOk then
    FOk := FRE.ExecNext;
end;

{$ELSE}

constructor TRx.Create(const Patron, Texto: string; IgnoreCase, SingleLine: Boolean);
var
  Opts: TRegExOptions;
begin
  inherited Create;
  Opts := [];
  if IgnoreCase then
    Include(Opts, roIgnoreCase);
  if SingleLine then
    Include(Opts, roSingleLine);
  FM := TRegEx.Match(Texto, Patron, Opts);
end;

destructor TRx.Destroy;
begin
  inherited Destroy;
end;

function TRx.Success: Boolean;
begin
  Result := FM.Success;
end;

function TRx.Group(N: Integer): string;
begin
  if FM.Success and (N < FM.Groups.Count) then
    Result := FM.Groups[N].Value
  else
    Result := '';
end;

procedure TRx.Next;
begin
  FM := FM.NextMatch;
end;

{$ENDIF}

// Primera coincidencia: devuelve el grupo indicado
function RxPrimero(const Patron, Texto: string; IgnoreCase, SingleLine: Boolean; Grupo: Integer; out Valor: string): Boolean;
var
  R: TRx;
begin
  Valor := '';
  R := TRx.Create(Patron, Texto, IgnoreCase, SingleLine);
  try
    Result := R.Success;
    if Result then
      Valor := R.Group(Grupo);
  finally
    R.Free;
  end;
end;

function EndsWithText(const S, SubStr: string): Boolean;
var
  LenS, LenSub: Integer;
begin
  LenS := Length(S);
  LenSub := Length(SubStr);
  if LenSub > LenS then
    Exit(False);
  Result := SameText(Copy(S, LenS - LenSub + 1, LenSub), SubStr);
end;

// ===========================================================================
// ZIP: envoltorio comun (Delphi: TZipFile / FPC: TUnZipper)
// ===========================================================================

type
  TZipLector = class
  private
    FNombres: TStringList;
{$IFDEF FPC}
    FDatos: TDictionary<string, string>;
    procedure OnCrear(Sender: TObject; var AStream: TStream; AItem: TFullZipFileEntry);
    procedure OnTerminar(Sender: TObject; var AStream: TStream; AItem: TFullZipFileEntry);
    procedure Abrir(const Archivo: string; const Extensiones: array of string);
{$ELSE}
    FZip: TZipFile;
    FStream: TBytesStream;
    procedure CargarNombres;
{$ENDIF}
  public
    constructor Create(const Archivo: string; const Extensiones: array of string);
    constructor CreateFromBytes(const Datos: TBytes; const Extensiones: array of string);
    destructor Destroy; override;
    function Count: Integer;
    function Nombre(I: Integer): string;
    function LeerTexto(const NombreEntrada: string): string;
    function LeerBytes(const NombreEntrada: string): TBytes;
  end;

{$IFDEF FPC}

constructor TZipLector.Create(const Archivo: string; const Extensiones: array of string);
begin
  inherited Create;
  FNombres := TStringList.Create;
  FDatos := TDictionary<string, string>.Create;
  Abrir(Archivo, Extensiones);
end;

constructor TZipLector.CreateFromBytes(const Datos: TBytes; const Extensiones: array of string);
var
  Tmp: string;
  FS: TFileStream;
begin
  inherited Create;
  FNombres := TStringList.Create;
  FDatos := TDictionary<string, string>.Create;
  // TUnZipper solo lee de fichero: se vuelca el ZIP anidado a un temporal
  Tmp := GetTempFileName(GetTempDir, 'smc');
  FS := TFileStream.Create(Tmp, fmCreate);
  try
    if Length(Datos) > 0 then
      FS.WriteBuffer(Datos[0], Length(Datos));
  finally
    FS.Free;
  end;
  try
    Abrir(Tmp, Extensiones);
  finally
    DeleteFile(Tmp);
  end;
end;

procedure TZipLector.Abrir(const Archivo: string; const Extensiones: array of string);
var
  UnZ: TUnZipper;
  Quiero: TStringList;
  I, J: Integer;
  Nom: string;
begin
  UnZ := TUnZipper.Create;
  Quiero := TStringList.Create;
  try
    UnZ.FileName := Archivo;
    UnZ.Examine;
    for I := 0 to UnZ.Entries.Count - 1 do
    begin
      Nom := UnZ.Entries.FullEntries[I].ArchiveFileName;
      if (Nom = '') or (Nom[Length(Nom)] = '/') then
        Continue;
      for J := Low(Extensiones) to High(Extensiones) do
        if EndsWithText(Nom, Extensiones[J]) then
        begin
          Quiero.Add(Nom);
          Break;
        end;
    end;
    if Quiero.Count > 0 then
    begin
      UnZ.OnCreateStream := OnCrear;
      UnZ.OnDoneStream := OnTerminar;
      UnZ.UnZipFiles(Archivo, Quiero);
    end;
    FNombres.Assign(Quiero);
  finally
    Quiero.Free;
    UnZ.Free;
  end;
end;

procedure TZipLector.OnCrear(Sender: TObject; var AStream: TStream; AItem: TFullZipFileEntry);
begin
  AStream := TMemoryStream.Create;
end;

procedure TZipLector.OnTerminar(Sender: TObject; var AStream: TStream; AItem: TFullZipFileEntry);
var
  S: string;
begin
  SetLength(S, AStream.Size);
  if Length(S) > 0 then
  begin
    AStream.Position := 0;
    AStream.ReadBuffer(S[1], Length(S));
  end;
  FDatos.AddOrSetValue(AItem.ArchiveFileName, S);
  AStream.Free;
  AStream := nil;
end;

destructor TZipLector.Destroy;
begin
  FDatos.Free;
  FNombres.Free;
  inherited Destroy;
end;

function TZipLector.LeerTexto(const NombreEntrada: string): string;
begin
  if not FDatos.TryGetValue(NombreEntrada, Result) then
    raise Exception.Create('Entrada ZIP no encontrada: ' + NombreEntrada);
end;

function TZipLector.LeerBytes(const NombreEntrada: string): TBytes;
var
  S: string;
begin
  S := LeerTexto(NombreEntrada);
  SetLength(Result, Length(S));
  if Length(S) > 0 then
    Move(S[1], Result[0], Length(S));
end;

{$ELSE}

constructor TZipLector.Create(const Archivo: string; const Extensiones: array of string);
begin
  inherited Create;
  FNombres := TStringList.Create;
  FZip := TZipFile.Create;
  FZip.Open(Archivo, zmRead);
  CargarNombres;
end;

constructor TZipLector.CreateFromBytes(const Datos: TBytes; const Extensiones: array of string);
begin
  inherited Create;
  FNombres := TStringList.Create;
  FStream := TBytesStream.Create(Datos);
  FZip := TZipFile.Create;
  FZip.Open(FStream, zmRead);
  CargarNombres;
end;

procedure TZipLector.CargarNombres;
var
  Nom: TArray<string>;
  I: Integer;
begin
  Nom := FZip.FileNames;
  for I := 0 to Length(Nom) - 1 do
    FNombres.Add(Nom[I]);
end;

destructor TZipLector.Destroy;
begin
  FZip.Free;
  FStream.Free;
  FNombres.Free;
  inherited Destroy;
end;

function TZipLector.LeerTexto(const NombreEntrada: string): string;
var
  B: TBytes;
begin
  FZip.Read(NombreEntrada, B);
  Result := TEncoding.UTF8.GetString(B);
end;

function TZipLector.LeerBytes(const NombreEntrada: string): TBytes;
begin
  FZip.Read(NombreEntrada, Result);
end;

{$ENDIF}

function TZipLector.Count: Integer;
begin
  Result := FNombres.Count;
end;

function TZipLector.Nombre(I: Integer): string;
begin
  Result := FNombres[I];
end;

// ===========================================================================
// MINI PARSER JSON (sustituye a System.JSON)
// ===========================================================================

type
  EJSONSimple = class(Exception);

  TJKind = (jkObj, jkArr, jkStr, jkOtro);

  TJNode = class
  public
    Kind: TJKind;
    Str: string;
    Keys: TStringList;
    Hijos: array of TJNode;
    NumHijos: Integer;
    constructor Create(AKind: TJKind);
    destructor Destroy; override;
    procedure Agregar(Nodo: TJNode);
    function Get(const Nombre: string): TJNode;
  end;

  TJParser = class
  private
    FS: string;
    FP: Integer;
    procedure Blancos;
    function ParseString: string;
    function ParseValor: TJNode;
    function ParseObjeto: TJNode;
    function ParseArray: TJNode;
  end;

constructor TJNode.Create(AKind: TJKind);
begin
  inherited Create;
  Kind := AKind;
  NumHijos := 0;
  if Kind = jkObj then
    Keys := TStringList.Create
  else
    Keys := nil;
end;

destructor TJNode.Destroy;
var
  I: Integer;
begin
  for I := 0 to NumHijos - 1 do
    Hijos[I].Free;
  Keys.Free;
  inherited Destroy;
end;

procedure TJNode.Agregar(Nodo: TJNode);
begin
  if NumHijos >= Length(Hijos) then
    SetLength(Hijos, NumHijos * 2 + 4);
  Hijos[NumHijos] := Nodo;
  Inc(NumHijos);
end;

function TJNode.Get(const Nombre: string): TJNode;
var
  I: Integer;
begin
  Result := nil;
  if (Kind <> jkObj) or (Keys = nil) then
    Exit;
  for I := 0 to Keys.Count - 1 do
    if Keys[I] = Nombre then
    begin
      Result := Hijos[I];
      Exit;
    end;
end;

function CodigoATexto(Cod: Integer): string;
begin
{$IFDEF FPC}
  if Cod < $80 then
    Result := Chr(Cod)
  else if Cod < $800 then
    Result := Chr($C0 or (Cod shr 6)) + Chr($80 or (Cod and $3F))
  else
    Result := Chr($E0 or (Cod shr 12)) + Chr($80 or ((Cod shr 6) and $3F)) + Chr($80 or (Cod and $3F));
{$ELSE}
  Result := Char(Cod);
{$ENDIF}
end;

procedure TJParser.Blancos;
begin
  while (FP <= Length(FS)) and CharInSet(FS[FP], [' ', #9, #10, #13]) do
    Inc(FP);
end;

function TJParser.ParseString: string;
var
  Ini, Cod: Integer;
  C: Char;
  Hex: string;
begin
  Result := '';
  Inc(FP); // comilla de apertura
  Ini := FP;
  while FP <= Length(FS) do
  begin
    C := FS[FP];
    if C = '"' then
    begin
      Result := Result + Copy(FS, Ini, FP - Ini);
      Inc(FP);
      Exit;
    end
    else if C = '\' then
    begin
      Result := Result + Copy(FS, Ini, FP - Ini);
      Inc(FP);
      if FP > Length(FS) then
        Break;
      case FS[FP] of
        'n': Result := Result + #10;
        'r': Result := Result + #13;
        't': Result := Result + #9;
        'b': Result := Result + #8;
        'f': Result := Result + #12;
        'u':
          begin
            Hex := Copy(FS, FP + 1, 4);
            if Length(Hex) < 4 then
              raise EJSONSimple.Create('escape \u incompleto');
            Cod := StrToIntDef('$' + Hex, -1);
            if Cod < 0 then
              raise EJSONSimple.Create('escape \u invalido');
            Result := Result + CodigoATexto(Cod);
            Inc(FP, 4);
          end;
      else
        Result := Result + FS[FP]; // \" \\ \/
      end;
      Inc(FP);
      Ini := FP;
    end
    else
      Inc(FP);
  end;
  raise EJSONSimple.Create('cadena sin cerrar');
end;

function TJParser.ParseObjeto: TJNode;
var
  Clave: string;
  Valor: TJNode;
begin
  Result := TJNode.Create(jkObj);
  try
    Inc(FP); // {
    Blancos;
    if (FP <= Length(FS)) and (FS[FP] = '}') then
    begin
      Inc(FP);
      Exit;
    end;
    while True do
    begin
      Blancos;
      if (FP > Length(FS)) or (FS[FP] <> '"') then
        raise EJSONSimple.Create('clave esperada');
      Clave := ParseString;
      Blancos;
      if (FP > Length(FS)) or (FS[FP] <> ':') then
        raise EJSONSimple.Create('":" esperado');
      Inc(FP);
      Valor := ParseValor;
      Result.Keys.Add(Clave);
      Result.Agregar(Valor);
      Blancos;
      if FP > Length(FS) then
        raise EJSONSimple.Create('objeto sin cerrar');
      if FS[FP] = ',' then
        Inc(FP)
      else if FS[FP] = '}' then
      begin
        Inc(FP);
        Break;
      end
      else
        raise EJSONSimple.Create('separador invalido');
    end;
  except
    Result.Free;
    Result := nil;
    raise;
  end;
end;

function TJParser.ParseArray: TJNode;
var
  Valor: TJNode;
begin
  Result := TJNode.Create(jkArr);
  try
    Inc(FP); // [
    Blancos;
    if (FP <= Length(FS)) and (FS[FP] = ']') then
    begin
      Inc(FP);
      Exit;
    end;
    while True do
    begin
      Valor := ParseValor;
      Result.Agregar(Valor);
      Blancos;
      if FP > Length(FS) then
        raise EJSONSimple.Create('array sin cerrar');
      if FS[FP] = ',' then
        Inc(FP)
      else if FS[FP] = ']' then
      begin
        Inc(FP);
        Break;
      end
      else
        raise EJSONSimple.Create('separador invalido');
    end;
  except
    Result.Free;
    Result := nil;
    raise;
  end;
end;

function TJParser.ParseValor: TJNode;
var
  S: string;
  Ini: Integer;
begin
  Blancos;
  if FP > Length(FS) then
    raise EJSONSimple.Create('fin inesperado');
  case FS[FP] of
    '{': Result := ParseObjeto;
    '[': Result := ParseArray;
    '"':
      begin
        S := ParseString;
        Result := TJNode.Create(jkStr);
        Result.Str := S;
      end;
  else
    Ini := FP;
    while (FP <= Length(FS)) and not CharInSet(FS[FP], [',', '}', ']', ' ', #9, #10, #13]) do
      Inc(FP);
    if FP = Ini then
      raise EJSONSimple.Create('valor invalido');
    Result := TJNode.Create(jkOtro);
    Result.Str := Copy(FS, Ini, FP - Ini);
  end;
end;

// Devuelve nil si el texto no es JSON valido
function ParsearJSON(const S: string): TJNode;
var
  P: TJParser;
begin
  P := TJParser.Create;
  try
    P.FS := S;
    P.FP := 1;
    try
      Result := P.ParseValor;
    except
      Result := nil;
    end;
  finally
    P.Free;
  end;
end;

// ===========================================================================
// FUNCIONES AUXILIARES
// ===========================================================================

function StartsWithStr(const S, Prefix: string): Boolean;
begin
  Result := Copy(S, 1, Length(Prefix)) = Prefix;
end;

function LastCharPos(Ch: Char; const S: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := Length(S) downto 1 do
    if S[I] = Ch then
      Exit(I);
end;

function ContarLineas(const S: string): Integer;
var
  I: Integer;
begin
  Result := 1;
  for I := 1 to Length(S) do
    if S[I] = #10 then
      Inc(Result);
end;

function UnirTextos(const Items: TTextos; const Sep: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to Length(Items) - 1 do
  begin
    if I > 0 then
      Result := Result + Sep;
    Result := Result + Items[I];
  end;
end;

function IndiceDeClave(const Clave: string): Integer;
begin
  // las claves de ordenacion acaban en 8 digitos con el indice original
  Result := StrToInt(Copy(Clave, Length(Clave) - 7, 8));
end;

procedure LimpiarPOU(var P: TPOUInfo);
begin
  P.Nombre := '';
  P.TipoPOU := '';
  SetLength(P.Variables, 0);
  P.Codigo := '';
  SetLength(P.Secciones, 0);
  P.InterfazCompilada := '';
end;

// Escribe el texto en UTF-8 con BOM (equivale a SaveToFile(..., TEncoding.UTF8))
procedure GuardarTextoUTF8(const Archivo, Texto: string);
const
  BOM: array[0..2] of Byte = ($EF, $BB, $BF);
var
  FS: TFileStream;
{$IFNDEF FPC}
  B: TBytes;
{$ENDIF}
begin
  FS := TFileStream.Create(Archivo, fmCreate);
  try
    FS.WriteBuffer(BOM, 3);
{$IFDEF FPC}
    if Length(Texto) > 0 then
      FS.WriteBuffer(Texto[1], Length(Texto));
{$ELSE}
    B := TEncoding.UTF8.GetBytes(Texto);
    if Length(B) > 0 then
      FS.WriteBuffer(B[0], Length(B));
{$ENDIF}
  finally
    FS.Free;
  end;
end;

function DecodificarXML(const S: string): string;
begin
  Result := S;
  Result := StringReplace(Result, '&#xD;', '', [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '&#xA;', #10, [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '&#x9;', #9, [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '&gt;', '>', [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '&lt;', '<', [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '&amp;', '&', [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '&quot;', '"', [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '&apos;', '''', [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '&#13;', '', [rfReplaceAll]);
  Result := StringReplace(Result, '&#10;', #10, [rfReplaceAll]);
end;

function DecodificarJSON(const S: string): string;
begin
  Result := S;
  Result := StringReplace(Result, '\u000d\u000a', #13#10, [rfReplaceAll]);
  Result := StringReplace(Result, '\u000d', #13, [rfReplaceAll]);
  Result := StringReplace(Result, '\u000a', #10, [rfReplaceAll]);
  Result := StringReplace(Result, '\r\n', #13#10, [rfReplaceAll]);
  Result := StringReplace(Result, '\n', #10, [rfReplaceAll]);
  Result := StringReplace(Result, '\t', #9, [rfReplaceAll]);
  Result := StringReplace(Result, '\"', '"', [rfReplaceAll]);
  Result := StringReplace(Result, '\\', '\', [rfReplaceAll]);
end;

function DictGetDef(Dict: TDictionary<string, string>; const Key, DefVal: string): string;
begin
  if not Dict.TryGetValue(Key, Result) then
    Result := DefVal;
end;

function EscaparCSV(const S: string): string;
begin
  if ContainsText(S, ';') or ContainsText(S, '"') or ContainsText(S, #13) or ContainsText(S, #10) then
    Result := '"' + StringReplace(S, '"', '""', [rfReplaceAll]) + '"'
  else
    Result := S;
end;

function LimpiarDireccion(const TextoAT: string): string;
var
  P: Integer;
begin
  Result := '';
  if TextoAT = '' then
    Exit;
  if ContainsText(TextoAT, 'IOBus://') or ContainsText(TextoAT, 'BuiltInIO://') then
  begin
    P := LastCharPos('/', TextoAT);
    if P > 0 then
      Result := Copy(TextoAT, P + 1, MaxInt)
    else
      Result := TextoAT;
    Exit;
  end;
  Result := TextoAT;
end;

function InferirRW(const Direccion, Comentario: string): string;
var
  Texto: string;
begin
  Texto := LowerCase(Direccion + ' ' + Comentario);
  if ContainsText(Texto, 'input') or ContainsText(Texto, 'entrada') or ContainsText(Texto, '%i') then
    Exit('R');
  if ContainsText(Texto, 'output') or ContainsText(Texto, 'salida') or ContainsText(Texto, '%q') then
    Exit('W');
  Result := 'R/W';
end;

function ExtraerNumero(const S: string): Integer;
var
  I: Integer;
  Num: string;
begin
  Result := 9999;
  Num := '';
  for I := 1 to Length(S) do
    if CharInSet(S[I], ['0'..'9']) then
      Num := Num + S[I];
  if Num <> '' then
    Result := StrToIntDef(Num, 9999);
end;

function NombreCategoria(Cat: TIOCategoria): string;
begin
  case Cat of
    catDI:
      Result := 'DI (Entrada Digital)';
    catDO:
      Result := 'DO (Salida Digital)';
    catAI:
      Result := 'AI (Entrada Analogica)';
    catAO:
      Result := 'AO (Salida Analogica)';
    catMem:
      Result := 'MEM (Variable CJ Mapeada)';
  else
    Result := '???';
  end;
end;

function NombreCategoriaCorto(Cat: TIOCategoria): string;
begin
  case Cat of
    catDI:
      Result := 'DI';
    catDO:
      Result := 'DO';
    catAI:
      Result := 'AI';
    catAO:
      Result := 'AO';
    catMem:
      Result := 'MEM';
  else
    Result := '??';
  end;
end;

function ExtraerAtributoXML(const Tag, Attr: string): string;
var
  V: string;
begin
  Result := '';
  if RxPrimero(Attr + '="([^"]*)"', Tag, True, False, 1, V) then
    Result := V;
end;

function ExtraerGUIDDeFichero(const NombreArchivo: string): string;
begin
  Result := ChangeFileExt(ExtractFileName(NombreArchivo), '');
  if Pos('/', Result) > 0 then
    Result := Copy(Result, LastCharPos('/', Result) + 1, MaxInt);
end;

// ===========================================================================
// ORDENACION (sin TComparer ni metodos anonimos)
// ===========================================================================

procedure OrdenarVariables(Lista: TList<TVarSysmac>);
var
  Claves: TStringList;
  Copia: array of TVarSysmac;
  I: Integer;
begin
  if Lista.Count < 2 then
    Exit;
  SetLength(Copia, Lista.Count);
  Claves := TStringList.Create;
  try
    Claves.CaseSensitive := True;
    for I := 0 to Lista.Count - 1 do
    begin
      Copia[I] := Lista[I];
      Claves.Add(UpperCase(Copia[I].Variable) + #1 + Format('%.8d', [I]));
    end;
    Claves.Sort;
    Lista.Clear;
    for I := 0 to Claves.Count - 1 do
      Lista.Add(Copia[IndiceDeClave(Claves[I])]);
  finally
    Claves.Free;
  end;
end;

procedure OrdenarPOUs(Lista: TList<TPOUInfo>);
var
  Claves: TStringList;
  Copia: array of TPOUInfo;
  I: Integer;
begin
  if Lista.Count < 2 then
    Exit;
  SetLength(Copia, Lista.Count);
  Claves := TStringList.Create;
  try
    Claves.CaseSensitive := True;
    for I := 0 to Lista.Count - 1 do
    begin
      Copia[I] := Lista[I];
      Claves.Add(UpperCase(Copia[I].TipoPOU) + #1 + UpperCase(Copia[I].Nombre) + #1 + Format('%.8d', [I]));
    end;
    Claves.Sort;
    Lista.Clear;
    for I := 0 to Claves.Count - 1 do
      Lista.Add(Copia[IndiceDeClave(Claves[I])]);
  finally
    Claves.Free;
  end;
end;

procedure OrdenarIOPoints(Lista: TList<TIOPoint>);
var
  Claves: TStringList;
  Copia: array of TIOPoint;
  I: Integer;
begin
  if Lista.Count < 2 then
    Exit;
  SetLength(Copia, Lista.Count);
  Claves := TStringList.Create;
  try
    Claves.CaseSensitive := True;
    for I := 0 to Lista.Count - 1 do
    begin
      Copia[I] := Lista[I];
      Claves.Add(IntToStr(Ord(Copia[I].Categoria)) + #1 + UpperCase(Copia[I].Ubicacion) + #1 +
        Format('%.10d', [Copia[I].OrdenFisico]) + #1 + Format('%.8d', [I]));
    end;
    Claves.Sort;
    Lista.Clear;
    for I := 0 to Claves.Count - 1 do
      Lista.Add(Copia[IndiceDeClave(Claves[I])]);
  finally
    Claves.Free;
  end;
end;

// ===========================================================================
// OPCIONES POR DEFECTO
// ===========================================================================

function OpcionesTodas: TOpcionesExtraccion;
begin
  Result.GenVariablesCSV := True;
  Result.GenCodigoFuente := True;
  Result.GenEstructurasDatos := True;
  Result.GenMapaIO_TXT := True;
  Result.GenMapaIO_CSV := True;
  Result.GenEstructuraPOUs := True;
  Result.GenConexionesFB := True;
  Result.GenConfigPLC := True;
end;

// ===========================================================================
// PARSEO OEM
// ===========================================================================

procedure ParsearOEM(const Contenido: string; OEMMap: TDictionary<string, TOEMEntry>);
var
  R: TRx;
  Attrs, Tipo, SubTipo, Nombre, ID: string;
  Entry: TOEMEntry;
  CurrentPOU, CurrentTipo: string;
  InPOU: Boolean;
begin
  CurrentPOU := '';
  CurrentTipo := '';
  InPOU := False;
  R := TRx.Create('<Entity\s+([^>]+?)/?>', Contenido, False, True);
  try
    while R.Success do
    begin
      Attrs := R.Group(1);
      Tipo := ExtraerAtributoXML(Attrs, 'type');
      SubTipo := ExtraerAtributoXML(Attrs, 'subtype');
      Nombre := ExtraerAtributoXML(Attrs, 'name');
      ID := ExtraerAtributoXML(Attrs, 'id');
      if ID = '' then
      begin
        R.Next;
        Continue;
      end;

      if (Tipo = 'FunctionBlock') then
      begin
        CurrentPOU := Nombre;
        CurrentTipo := 'FUNCTION_BLOCK';
        InPOU := True;
      end
      else if (Tipo = 'Function') then
      begin
        CurrentPOU := Nombre;
        CurrentTipo := 'FUNCTION';
        InPOU := True;
      end
      else if (Tipo = 'Program') then
      begin
        CurrentPOU := Nombre;
        CurrentTipo := 'PROGRAM';
        InPOU := True;
      end
      else if (Tipo = 'Variables') then
      begin
        if ContainsText(SubTipo, 'Global') then
        begin
          Entry.POUNombre := 'Variables_Globales';
          Entry.POUTipo := 'GLOBAL';
          Entry.Rol := 'VARS';
          Entry.SeccionNombre := '';
          OEMMap.AddOrSetValue(ID, Entry);
        end
        else if InPOU then
        begin
          Entry.POUNombre := CurrentPOU;
          Entry.POUTipo := CurrentTipo;
          Entry.Rol := 'VARS';
          Entry.SeccionNombre := '';
          OEMMap.AddOrSetValue(ID, Entry);
        end;
      end
      else if (Tipo = 'PouBody') then
      begin
        if InPOU then
        begin
          Entry.POUNombre := CurrentPOU;
          Entry.POUTipo := CurrentTipo;
          Entry.Rol := 'CODE';
          Entry.SeccionNombre := Nombre;
          OEMMap.AddOrSetValue(ID, Entry);
        end;
      end
      else if (Tipo = 'PouBodySourceHolder') then
      begin
        if InPOU then
        begin
          Entry.POUNombre := CurrentPOU;
          Entry.POUTipo := CurrentTipo;
          Entry.Rol := 'SOURCE';
          Entry.SeccionNombre := '';
          OEMMap.AddOrSetValue(ID, Entry);
        end;
      end
      else if (Tipo = 'Inline') then
      begin
        if InPOU then
        begin
          Entry.POUNombre := CurrentPOU;
          Entry.POUTipo := CurrentTipo;
          Entry.Rol := 'INLINE';
          Entry.SeccionNombre := '';
          OEMMap.AddOrSetValue(ID, Entry);
        end;
      end
      else if (Tipo = 'DataType') then
      begin
        Entry.POUNombre := Nombre;
        Entry.POUTipo := 'DATATYPE';
        Entry.Rol := 'DATA';
        Entry.SeccionNombre := '';
        OEMMap.AddOrSetValue(ID, Entry);
      end
      else if (Tipo = 'NexTask') then
      begin
        Entry.POUNombre := Nombre;
        Entry.POUTipo := 'TASK';
        Entry.Rol := 'CONFIG';
        Entry.SeccionNombre := '';
        OEMMap.AddOrSetValue(ID, Entry);
      end;
      R.Next;
    end;
  finally
    R.Free;
  end;
end;

// ===========================================================================
// PARSEO LINEA ++D=
// ===========================================================================

function ParsearLineaDatos(const Linea: string; out VarRec: TVarSysmac): Boolean;
var
  I, Ini, PosIgual: Integer;
  Parte, K, V, GVal: string;
  Datos: TDictionary<string, string>;
begin
  Result := False;
  Datos := TDictionary<string, string>.Create;
  try
    // Separar por tabuladores (campos K=V)
    Ini := 1;
    for I := 1 to Length(Linea) + 1 do
      if (I > Length(Linea)) or (Linea[I] = #9) then
      begin
        Parte := Copy(Linea, Ini, I - Ini);
        Ini := I + 1;
        PosIgual := Pos('=', Parte);
        if PosIgual > 1 then
        begin
          K := Copy(Parte, 1, PosIgual - 1);
          V := Copy(Parte, PosIgual + 1, MaxInt);
          while (Length(K) > 0) and (K[1] = '+') do
            Delete(K, 1, 1);
          Datos.AddOrSetValue(K, V);
        end;
      end;
    if not Datos.ContainsKey('N') then
      Exit;
    VarRec.Variable := DictGetDef(Datos, 'N', '');
    VarRec.Tipo := DictGetDef(Datos, 'D', 'BOOL');
    VarRec.DireccionRaw := DictGetDef(Datos, 'AT', '');
    VarRec.Comentario := DecodificarXML(DictGetDef(Datos, 'Com', ''));
    VarRec.ValorInicial := DictGetDef(Datos, 'IV', '');
    VarRec.Retentiva := DictGetDef(Datos, 'R', '') = '1';
    VarRec.ReadOnly := DictGetDef(Datos, 'RO', '') = '1';
    VarRec.Orden := StrToIntDef(DictGetDef(Datos, 'Ord', '-1'), -1);
    GVal := UpperCase(DictGetDef(Datos, 'G', ''));
    VarRec.Scope := GVal;
    if ContainsText(GVal, 'GLOBAL') then
      VarRec.Grupo := 'Global'
    else
      VarRec.Grupo := 'Local';
    VarRec.Puerto := LimpiarDireccion(VarRec.DireccionRaw);
    VarRec.RW := InferirRW(VarRec.DireccionRaw, VarRec.Comentario);
    Result := True;
  finally
    Datos.Free;
  end;
end;

// ===========================================================================
// PARSEO SLWD
// ===========================================================================

procedure ParsearSLWD(const Contenido: string; var POUVars: TPOUVarArray);
var
  Lineas: TStringList;
  I: Integer;
  Linea, ScopeActual: string;
  PV: TPOUVar;
  VR: TVarSysmac;
  Lista: TList<TPOUVar>;
begin
  Lista := TList<TPOUVar>.Create;
  Lineas := TStringList.Create;
  try
    Lineas.Text := Contenido;
    ScopeActual := 'VAR';
    for I := 0 to Lineas.Count - 1 do
    begin
      Linea := Trim(Lineas[I]);
      if StartsWithStr(Linea, '+GN=') and not StartsWithStr(Linea, '++') then
      begin
        if ContainsText(Linea, 'VAR_INPUT') then
          ScopeActual := 'VAR_INPUT'
        else if ContainsText(Linea, 'VAR_OUTPUT') then
          ScopeActual := 'VAR_OUTPUT'
        else if ContainsText(Linea, 'VAR_EXTERNAL') then
          ScopeActual := 'VAR_EXTERNAL'
        else if ContainsText(Linea, 'VAR_GLOBAL') then
          ScopeActual := 'VAR_GLOBAL'
        else if ContainsText(Linea, 'RETURN') then
          ScopeActual := 'RETURN'
        else
          ScopeActual := 'VAR';
        Continue;
      end;
      if StartsWithStr(Linea, '++D=') then
        if ParsearLineaDatos(Linea, VR) then
        begin
          PV.Nombre := VR.Variable;
          PV.Tipo := VR.Tipo;
          PV.Scope := ScopeActual;
          PV.Comentario := VR.Comentario;
          PV.Retentiva := VR.Retentiva;
          PV.ReadOnly := VR.ReadOnly;
          PV.ValorInicial := VR.ValorInicial;
          PV.Orden := VR.Orden;
          Lista.Add(PV);
        end;
    end;
    SetLength(POUVars, Lista.Count);
    for I := 0 to Lista.Count - 1 do
      POUVars[I] := Lista[I];
  finally
    Lista.Free;
    Lineas.Free;
  end;
end;

// ===========================================================================
// EXTRAER CODIGO ST
// ===========================================================================

function ExtraerCodigoSTTexto(const AContenido: string): string;
var
  R: TRx;
  SL: TStringList;
begin
  Result := '';
  if not (ContainsText(AContenido, 'IF ') or ContainsText(AContenido, 'CASE ') or ContainsText(AContenido, ':=')) then
    Exit;
  SL := TStringList.Create;
  try
    R := TRx.Create('<Text>(.*?)</Text>', AContenido, True, True);
    try
      while R.Success do
      begin
        SL.Add(R.Group(1));
        R.Next;
      end;
    finally
      R.Free;
    end;
    if Length(SL.Text) > 50 then
      Result := DecodificarXML(SL.Text);
  finally
    SL.Free;
  end;
end;

// ===========================================================================
// EXTRAER LADDER JSON
// ===========================================================================

// Devuelve el valor string de un campo de un objeto JSON, '' si no existe.
function JSONStr(Obj: TJNode; const Nombre: string): string;
var
  V: TJNode;
begin
  Result := '';
  if Obj = nil then
    Exit;
  V := Obj.Get(Nombre);
  if (V <> nil) and (V.Kind in [jkStr, jkOtro]) then
    Result := V.Str;
end;

// Separa un texto que contiene uno o varios objetos JSON de nivel superior
// concatenados (los .xml de codigo del NX5xx llevan varios), respetando las
// llaves que aparezcan dentro de cadenas.
procedure SepararObjetosJSON(const S: string; Lista: TStringList);
var
  I, Nivel, Inicio: Integer;
  EnString, Escape: Boolean;
  C: Char;
begin
  Nivel := 0;
  Inicio := 0;
  EnString := False;
  Escape := False;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if EnString then
    begin
      if Escape then
        Escape := False
      else if C = '\' then
        Escape := True
      else if C = '"' then
        EnString := False;
    end
    else
    begin
      case C of
        '"': EnString := True;
        '{':
          begin
            if Nivel = 0 then
              Inicio := I;
            Inc(Nivel);
          end;
        '}':
          begin
            if Nivel > 0 then
            begin
              Dec(Nivel);
              if (Nivel = 0) and (Inicio > 0) then
              begin
                Lista.Add(Copy(S, Inicio, I - Inicio + 1));
                Inicio := 0;
              end;
            end;
          end;
      end;
    end;
  end;
end;

// Recorre un array de pines (In/Out) de un FB y agrega cada PRM conectado.
procedure AgregarPinesFB(Arr: TJNode; const Dir, FBName, FBVar, Seccion: string; Conexiones: TList<TFBConexion>);
var
  I: Integer;
  PinObj: TJNode;
  Conex: TFBConexion;
  VarCon: string;
begin
  if (Arr = nil) or (Arr.Kind <> jkArr) then
    Exit;
  for I := 0 to Arr.NumHijos - 1 do
  begin
    PinObj := Arr.Hijos[I];
    if PinObj.Kind <> jkObj then
      Continue;
    if not SameText(JSONStr(PinObj, '__type'), 'PRM') then
      Continue;
    VarCon := JSONStr(PinObj, 'Var');
    if VarCon = '' then
      Continue; // pin sin conectar
    Conex.NombreFB := FBName;
    Conex.Instancia := FBVar;
    Conex.SeccionOrigen := Seccion;
    Conex.Direccion := Dir;
    Conex.PinNombre := JSONStr(PinObj, 'Arg');
    Conex.TipoPin := JSONStr(PinObj, 'Type');
    Conex.VarConectada := VarCon;
    Conexiones.Add(Conex);
  end;
end;

procedure ExtraerLadderJSON(const AContenido: string; BloquesExtra: TStringList; Conexiones: TList<TFBConexion>; const SeccionNombre: string);
var
  R: TRx;
  Texto, FBName, FBVar: string;
  Objetos: TStringList;
  K, J: Integer;
  JV, CLs, FBObj: TJNode;
begin
  // 1) Codigo Structured Text embebido (InlineST)
  R := TRx.Create('"__type"\s*:\s*"IST"[^}]*"TXT"\s*:\s*"([^"]*)"', AContenido, True, True);
  try
    while R.Success do
    begin
      Texto := DecodificarJSON(R.Group(1));
      if Length(Texto) > 20 then
        BloquesExtra.Add(Format('(* --- Seccion: %s (InlineST) --- *)' + sLineBreak + '%s', [SeccionNombre, Texto]));
      R.Next;
    end;
  finally
    R.Free;
  end;

  // 2) Conexiones de FB (Ladder/FBD): parseo JSON real. En el formato NX5xx cada
  // call list (CLs) contiene items FB con Name/Var y arrays In/Out de pines PRM.
  Objetos := TStringList.Create;
  try
    SepararObjetosJSON(AContenido, Objetos);
    for K := 0 to Objetos.Count - 1 do
    begin
      JV := ParsearJSON(Objetos[K]);
      if JV = nil then
        Continue;
      try
        CLs := JV.Get('CLs');
        if (JV.Kind = jkObj) and (CLs <> nil) and (CLs.Kind = jkArr) then
          for J := 0 to CLs.NumHijos - 1 do
          begin
            FBObj := CLs.Hijos[J];
            if FBObj.Kind <> jkObj then
              Continue;
            if not SameText(JSONStr(FBObj, '__type'), 'FB') then
              Continue;
            FBName := JSONStr(FBObj, 'Name');
            FBVar := JSONStr(FBObj, 'Var');
            AgregarPinesFB(FBObj.Get('In'), 'IN', FBName, FBVar, SeccionNombre, Conexiones);
            AgregarPinesFB(FBObj.Get('Out'), 'OUT', FBName, FBVar, SeccionNombre, Conexiones);
          end;
      finally
        JV.Free;
      end;
    end;
  finally
    Objetos.Free;
  end;
end;

// ===========================================================================
// EXTRAER DUTs
// ===========================================================================

procedure ExtraerDUTs(const AContenido: string; DUTs: TDictionary<string, TDUTInfo>);
var
  M, MMbr: TRx;
  Attrs, MbrAttrs, Nombre, MbrNombre, MbrBase: string;
  DUT: TDUTInfo;
  Mbr: TDUTMember;
  MbrList: TList<TDUTMember>;
  I: Integer;
begin
  M := TRx.Create('<DataType\b([^>]*BaseType="STRUCT"[^>]*)>(.*?)</DataType>', AContenido, True, True);
  try
    while M.Success do
    begin
      Attrs := M.Group(1);
      Nombre := ExtraerAtributoXML(Attrs, 'Name');
      if (Nombre <> '') and not DUTs.ContainsKey(Nombre) then
      begin
        DUT.Nombre := Nombre;
        DUT.OffsetType := ExtraerAtributoXML(Attrs, 'OffsetType');
        MbrList := TList<TDUTMember>.Create;
        try
          MMbr := TRx.Create('<(DataType|Member)\b([^>]*?)\s*/?\s*>', M.Group(2), True, True);
          try
            while MMbr.Success do
            begin
              MbrAttrs := MMbr.Group(2);
              MbrNombre := ExtraerAtributoXML(MbrAttrs, 'Name');
              MbrBase := ExtraerAtributoXML(MbrAttrs, 'BaseType');
              if (MbrNombre <> '') and (MbrBase <> '') and (MbrBase <> 'STRUCT') then
              begin
                Mbr.Nombre := MbrNombre;
                Mbr.Tipo := MbrBase;
                Mbr.OffsetChannel := ExtraerAtributoXML(MbrAttrs, 'OffsetChannel');
                Mbr.OffsetBit := ExtraerAtributoXML(MbrAttrs, 'OffsetBit');
                Mbr.Comentario := DecodificarXML(ExtraerAtributoXML(MbrAttrs, 'Comment'));
                MbrList.Add(Mbr);
              end;
              MMbr.Next;
            end;
          finally
            MMbr.Free;
          end;
          SetLength(DUT.Miembros, MbrList.Count);
          for I := 0 to MbrList.Count - 1 do
            DUT.Miembros[I] := MbrList[I];
        finally
          MbrList.Free;
        end;
        if Length(DUT.Miembros) > 0 then
          DUTs.Add(Nombre, DUT);
      end;
      M.Next;
    end;
  finally
    M.Free;
  end;
end;

// ===========================================================================
// EXTRAER CONFIGURACION PLC
// ===========================================================================

procedure ExtraerConfigPLC(const Contenido, NombreArchivo: string; var Config: TPLCConfig);
var
  R: TRx;
  V: string;
begin
  if ContainsText(Contenido, 'SetUnit ') then
  begin
    if RxPrimero('SetUnit\s+([^"]+)"', Contenido, True, False, 1, V) then
    begin
      Config.Modelo := Trim(V);
      if ContainsText(Config.Modelo, ' Ver.') then
      begin
        Config.Version := Copy(Config.Modelo, Pos('Ver.', Config.Modelo) + 5, MaxInt);
        Config.Modelo := Trim(Copy(Config.Modelo, 1, Pos(' Ver.', Config.Modelo) - 1));
      end;
    end;
  end;
  if ContainsText(Contenido, 'NexCpuEipTcpIp') then
  begin
    // El NX5xx tiene doble puerto: ...IPAddressSettingPort1IPAddress / Port2...
    // Los modelos antiguos (NJ, NX1P) usan ...IPAddressSettingIPAddress (sin puerto).
    // Se ignora ...IPAddressInternalSetting... (red interna del backplane).
    // Grupos: 1 = "PortN" (opcional), 2 = N, 3 = valor
    R := TRx.Create('IPAddressSetting(Port(\d+))?IPAddress>\s*<CurrentValue>([^<]*)</CurrentValue>', Contenido, True, True);
    try
      while R.Success do
      begin
        if Trim(R.Group(3)) <> '' then
        begin
          if Config.IP <> '' then
            Config.IP := Config.IP + ' / ';
          if R.Group(2) <> '' then
            Config.IP := Config.IP + R.Group(3) + ' (Port' + R.Group(2) + ')'
          else
            Config.IP := Config.IP + R.Group(3);
        end;
        R.Next;
      end;
    finally
      R.Free;
    end;
    if RxPrimero('SubnetMask.*?<CurrentValue>([^<]+)</CurrentValue>', Contenido, True, True, 1, V) then
      Config.Mascara := V;
    if RxPrimero('DefaultGateway.*?<CurrentValue>([^<]+)</CurrentValue>', Contenido, True, True, 1, V) and (V <> '') then
      Config.Gateway := V;
  end;
  if ContainsText(Contenido, 'TaskExecutionCondition') then
  begin
    if RxPrimero('TaskExecutionCondition="(\d+)"', Contenido, False, False, 1, V) then
      Config.TaskPeriodo := V + ' us';
    if RxPrimero('ExecutionPriority="(\d+)"', Contenido, False, False, 1, V) then
      Config.TaskPrioridad := V;
    if RxPrimero('CycleTimeOverDetection="(\w+)"', Contenido, False, False, 1, V) then
      Config.CycleOverrun := V;
    if RxPrimero('TimeOutValue="(\d+)"', Contenido, False, False, 1, V) then
      Config.Timeout := V + ' ms';
    if RxPrimero('ProgramName="([^"]*)"', Contenido, False, False, 1, V) then
      Config.ProgramaAsociado := V;
  end;
  if ContainsText(Contenido, '<SolutionModel>') then
  begin
    if RxPrimero('<Author>([^<]+)</Author>', Contenido, False, False, 1, V) then
      Config.Autor := V;
    if RxPrimero('<DateCreated>([^<]+)</DateCreated>', Contenido, False, False, 1, V) then
      Config.FechaCreacion := Copy(V, 1, 19);
    if RxPrimero('<DateModified>([^<]+)</DateModified>', Contenido, False, False, 1, V) then
      Config.FechaModificacion := Copy(V, 1, 19);
    if RxPrimero('<PL>([^<]+)</PL>', Contenido, False, False, 1, V) then
      Config.Idioma := V;
  end;
  if ContainsText(Contenido, '<CompileVersion>') then
  begin
    if RxPrimero('<CompileVersion>([^<]+)</CompileVersion>', Contenido, False, False, 1, V) and (V <> '0.0,0.0') then
      Config.CompileVersion := V;
  end;
end;

// ===========================================================================
// EXTRAER INTERFACES COMPILADAS
// ===========================================================================

procedure ExtraerInterfacesCompiladas(Zip: TZipLector; const NombreZip: string; Interfaces: TDictionary<string, string>; LogCB: TLogCallback);
var
  InnerZip: TZipLector;
  I: Integer;
  Texto, NombrePOU, NombreInterno: string;
begin
  try
    InnerZip := TZipLector.CreateFromBytes(Zip.LeerBytes(NombreZip), ['.cxif2']);
    try
      for I := 0 to InnerZip.Count - 1 do
      begin
        NombreInterno := InnerZip.Nombre(I);
        if not EndsWithText(NombreInterno, '.cxif2') then
          Continue;
        Texto := InnerZip.LeerTexto(NombreInterno);
        if RxPrimero('(FUNCTION_BLOCK|FUNCTION)\s+\{[^}]*\}\s+(\w+)', Texto, False, False, 2, NombrePOU) then
          Interfaces.AddOrSetValue(NombrePOU, Trim(Texto));
      end;
    finally
      InnerZip.Free;
    end;
    if Assigned(LogCB) then
      LogCB(Format(' Interfaces compiladas (.cxif2): %d', [Interfaces.Count]));
  except
    on E: Exception do
      if Assigned(LogCB) then
        LogCB(' AVISO: No se pudo leer ZIP anidado: ' + E.Message);
  end;
end;

// ===========================================================================
// CLASIFICAR I/O
// ===========================================================================

function ClasificarIO(const V: TVarSysmac; out IO: TIOPoint): Boolean;
var
  Dir, Parte: string;
  P, P2: Integer;
begin
  Result := False;
  Dir := V.DireccionRaw;
  if Dir = '' then
    Exit;
  IO.Variable := V.Variable;
  IO.Tipo := V.Tipo;
  IO.DireccionFull := Dir;
  IO.Comentario := V.Comentario;
  IO.Bus := '';
  IO.Ubicacion := '';
  IO.Slot := '';
  IO.CanalBit := '';
  IO.Categoria := catMem;
  IO.OrdenFisico := 0;
  if ContainsText(Dir, 'BuiltInIO://') then
  begin
    IO.Bus := 'BuiltInIO';
    P := Pos('://', Dir);
    Parte := Copy(Dir, P + 3, MaxInt);
    P2 := LastCharPos('/', Parte);
    if P2 > 0 then
    begin
      IO.Ubicacion := Copy(Parte, 1, P2 - 1);
      IO.CanalBit := Copy(Parte, P2 + 1, MaxInt);
    end
    else
    begin
      IO.Ubicacion := '';
      IO.CanalBit := Parte;
    end;
    P := Pos('#', IO.Ubicacion);
    if P > 0 then
      IO.Slot := Copy(IO.Ubicacion, P, MaxInt)
    else
      IO.Slot := '#0';
    if ContainsText(IO.CanalBit, 'Input') then
      IO.Categoria := catDI
    else
      IO.Categoria := catDO;
    IO.OrdenFisico := ExtraerNumero(IO.CanalBit);
    Result := True;
    Exit;
  end;
  if ContainsText(Dir, 'IOBus://') then
  begin
    IO.Bus := 'IOBus';
    P := Pos('://', Dir);
    Parte := Copy(Dir, P + 3, MaxInt);
    P2 := Pos('/', Parte);
    if P2 > 0 then
    begin
      IO.Ubicacion := Copy(Parte, 1, P2 - 1);
      IO.CanalBit := Copy(Parte, P2 + 1, MaxInt);
    end
    else
    begin
      IO.Ubicacion := Parte;
      IO.CanalBit := '';
    end;
    P := Pos('#', IO.Ubicacion);
    if P > 0 then
      IO.Slot := Copy(IO.Ubicacion, P, MaxInt)
    else
      IO.Slot := '';
    if ContainsText(IO.CanalBit, 'Output') then
    begin
      if ContainsText(IO.CanalBit, 'Analog') then
        IO.Categoria := catAO
      else
        IO.Categoria := catDO;
    end
    else
    begin
      if ContainsText(IO.CanalBit, 'Analog') then
        IO.Categoria := catAI
      else
        IO.Categoria := catDI;
    end;
    IO.OrdenFisico := ExtraerNumero(IO.CanalBit);
    Result := True;
    Exit;
  end;
  if StartsWithStr(Dir, '%') then
  begin
    IO.Bus := 'CJ';
    IO.Ubicacion := '';
    IO.Slot := '';
    IO.CanalBit := Dir;
    IO.Categoria := catMem;
    IO.OrdenFisico := ExtraerNumero(Dir);
    Result := True;
  end;
end;

// ===========================================================================
// GENERAR DECLARACIONES IEC 61131-3
// ===========================================================================

function GenerarDeclaraciones(const Vars: TPOUVarArray): string;
var
  SL: TStringList;
  ScopeActual: string;
  I, Idx: Integer;
  PV: TPOUVar;
  Linea, ScopeHeader: string;
  HayRetentiva: Boolean;
begin
  SL := TStringList.Create;
  try
    ScopeActual := '';
    for I := 0 to Length(Vars) - 1 do
    begin
      PV := Vars[I];
      if PV.ReadOnly and SameText(PV.Nombre, 'EN') then
        Continue;
      if PV.Scope <> ScopeActual then
      begin
        if ScopeActual <> '' then
          SL.Add('END_VAR');
        ScopeActual := PV.Scope;
        HayRetentiva := False;
        if ScopeActual = 'VAR' then
          for Idx := I to Length(Vars) - 1 do
          begin
            if Vars[Idx].Scope <> ScopeActual then
              Break;
            if Vars[Idx].Retentiva then
            begin
              HayRetentiva := True;
              Break;
            end;
          end;
        if HayRetentiva then
          ScopeHeader := ScopeActual + ' RETAIN'
        else
          ScopeHeader := ScopeActual;
        SL.Add(ScopeHeader);
      end;
      Linea := Format(' %-28s : %s', [PV.Nombre, PV.Tipo]);
      if PV.ValorInicial <> '' then
        Linea := Linea + ' := ' + PV.ValorInicial;
      Linea := Linea + ';';
      if PV.Comentario <> '' then
        Linea := Linea + ' (* ' + PV.Comentario + ' *)';
      SL.Add(Linea);
    end;
    if ScopeActual <> '' then
      SL.Add('END_VAR');
    Result := SL.Text;
  finally
    SL.Free;
  end;
end;

// ===========================================================================
// GENERADORES DE FICHEROS DE SALIDA
// ===========================================================================

procedure GenerarCSV(const NombreArchivo: string; Variables: TList<TVarSysmac>; LogCB: TLogCallback);
var
  SL: TStringList;
  I: Integer;
  V: TVarSysmac;
begin
  SL := TStringList.Create;
  try
    SL.Add('Variable;Tipo;Puerto;RW;Comentario;DireccionHW;Scope;Retentiva;ValorInicial');
    for I := 0 to Variables.Count - 1 do
    begin
      V := Variables[I];
      SL.Add(Format('%s;%s;%s;%s;%s;%s;%s;%s;%s', [EscaparCSV(V.Variable), EscaparCSV(V.Tipo), EscaparCSV(V.Puerto), V.RW, EscaparCSV(V.Comentario), EscaparCSV(V.DireccionRaw), V.Scope,
        IfThen(V.Retentiva, 'SI', ''), EscaparCSV(V.ValorInicial)]));
    end;
    GuardarTextoUTF8(NombreArchivo, SL.Text);
    if Assigned(LogCB) then
      LogCB(Format(' -> %s (%d variables)', [ExtractFileName(NombreArchivo), Variables.Count]));
  finally
    SL.Free;
  end;
end;

procedure GenerarCodigoFuente(const NombreArchivo: string; Variables: TList<TVarSysmac>; POUs: TList<TPOUInfo>; BloquesExtra: TStringList; LogCB: TLogCallback);
var
  SL: TStringList;
  I: Integer;
  V: TVarSysmac;
  POU: TPOUInfo;
  Flags, Decl: string;
begin
  SL := TStringList.Create;
  try
    SL.Add('================================================================');
    SL.Add(' EXTRACCION COMPLETA DE PROYECTO SYSMAC STUDIO');
    SL.Add(' Generado: ' + DateTimeToStr(Now));
    SL.Add('================================================================');
    SL.Add('');
    SL.Add('================================================================');
    SL.Add(' TABLA DE VARIABLES GLOBALES');
    SL.Add('================================================================');
    SL.Add(Format(' %-28s %-30s %-8s %-30s %-10s %s', ['VARIABLE', 'TIPO', 'R/W', 'DIRECCION', 'SCOPE', 'COMENTARIO']));
    SL.Add(StringOfChar('-', 150));
    for I := 0 to Variables.Count - 1 do
    begin
      V := Variables[I];
      Flags := '';
      if V.Retentiva then
        Flags := Flags + ' [RET]';
      if V.ValorInicial <> '' then
        Flags := Flags + ' IV=' + V.ValorInicial;
      SL.Add(Format(' %-28s %-30s %-8s %-30s %-10s %s%s', [V.Variable, V.Tipo, V.RW, V.Puerto, V.Scope, V.Comentario, Flags]));
    end;
    SL.Add('');
    SL.Add('================================================================');
    SL.Add(' CODIGO FUENTE POR POU (con declaraciones IEC 61131-3)');
    SL.Add('================================================================');
    for I := 0 to POUs.Count - 1 do
    begin
      POU := POUs[I];
      if (POU.Codigo = '') and (POU.TipoPOU = 'GLOBAL') then
        Continue;
      SL.Add('');
      SL.Add(StringOfChar('=', 70));
      if POU.TipoPOU = 'FUNCTION' then
        SL.Add('FUNCTION ' + POU.Nombre + ' : BOOL')
      else if POU.TipoPOU = 'FUNCTION_BLOCK' then
        SL.Add('FUNCTION_BLOCK ' + POU.Nombre)
      else if POU.TipoPOU = 'PROGRAM' then
        SL.Add('PROGRAM ' + POU.Nombre)
      else
        SL.Add('(* ' + POU.TipoPOU + ': ' + POU.Nombre + ' *)');
      SL.Add(StringOfChar('=', 70));
      Decl := GenerarDeclaraciones(POU.Variables);
      if Decl <> '' then
        SL.Add(Decl);
      if POU.Codigo <> '' then
      begin
        SL.Add('(* --- Codigo --- *)');
        SL.Add(POU.Codigo);
      end
      else
        SL.Add('(* Codigo en Ladder/FBD - ver Conexiones_FB.txt *)');
      if POU.TipoPOU = 'FUNCTION' then
        SL.Add('END_FUNCTION')
      else if POU.TipoPOU = 'FUNCTION_BLOCK' then
        SL.Add('END_FUNCTION_BLOCK')
      else if POU.TipoPOU = 'PROGRAM' then
        SL.Add('END_PROGRAM');
    end;
    if BloquesExtra.Count > 0 then
    begin
      SL.Add('');
      SL.Add('================================================================');
      SL.Add(' SECCIONES PROGRAMA (Ladder / InlineST)');
      SL.Add('================================================================');
      for I := 0 to BloquesExtra.Count - 1 do
      begin
        SL.Add('');
        SL.Add(BloquesExtra[I]);
      end;
    end;
    GuardarTextoUTF8(NombreArchivo, SL.Text);
    if Assigned(LogCB) then
      LogCB(Format(' -> %s (%d POUs)', [ExtractFileName(NombreArchivo), POUs.Count]));
  finally
    SL.Free;
  end;
end;

procedure GenerarDUTs(const NombreArchivo: string; DUTs: TDictionary<string, TDUTInfo>; LogCB: TLogCallback);
var
  SL, Claves: TStringList;
  I, J: Integer;
  DUT: TDUTInfo;
  Key: string;
begin
  SL := TStringList.Create;
  Claves := TStringList.Create;
  try
    SL.Add('================================================================');
    SL.Add(' ESTRUCTURAS DE DATOS (DUTs / STRUCTs)');
    SL.Add(' Generado: ' + DateTimeToStr(Now));
    SL.Add('================================================================');
    SL.Add('');
    for Key in DUTs.Keys do
      Claves.Add(Key);
    Claves.Sort;
    for I := 0 to Claves.Count - 1 do
    begin
      DUT := DUTs[Claves[I]];
      SL.Add('TYPE ' + DUT.Nombre + ' :');
      SL.Add('STRUCT');
      for J := 0 to Length(DUT.Miembros) - 1 do
        SL.Add(Format(' %-30s : %-12s (* Offset: Ch=%s Bit=%s %s *)', [DUT.Miembros[J].Nombre, DUT.Miembros[J].Tipo + ';', DUT.Miembros[J].OffsetChannel, DUT.Miembros[J].OffsetBit,
          DUT.Miembros[J].Comentario]));
      SL.Add('END_STRUCT');
      SL.Add('END_TYPE');
      SL.Add('');
    end;
    GuardarTextoUTF8(NombreArchivo, SL.Text);
    if Assigned(LogCB) then
      LogCB(Format(' -> %s (%d estructuras)', [ExtractFileName(NombreArchivo), DUTs.Count]));
  finally
    Claves.Free;
    SL.Free;
  end;
end;

procedure GenerarMapaIO_TXT(const NombreArchivo: string; IOPoints: TList<TIOPoint>; LogCB: TLogCallback);
var
  SL: TStringList;
  I: Integer;
  IO: TIOPoint;
  CatActual: TIOCategoria;
  PrimerGrupo, HayCategoria: Boolean;
  ContDI, ContDO, ContAI, ContAO, ContMem: Integer;
begin
  SL := TStringList.Create;
  try
    SL.Add('================================================================');
    SL.Add(' MAPA DE ENTRADAS / SALIDAS HARDWARE');
    SL.Add(' Generado: ' + DateTimeToStr(Now));
    SL.Add('================================================================');
    SL.Add('');
    ContDI := 0;
    ContDO := 0;
    ContAI := 0;
    ContAO := 0;
    ContMem := 0;
    for I := 0 to IOPoints.Count - 1 do
      case IOPoints[I].Categoria of
        catDI:
          Inc(ContDI);
        catDO:
          Inc(ContDO);
        catAI:
          Inc(ContAI);
        catAO:
          Inc(ContAO);
        catMem:
          Inc(ContMem);
      end;
    SL.Add(Format(' Resumen: %d DI | %d DO | %d AI | %d AO | %d MEM', [ContDI, ContDO, ContAI, ContAO, ContMem]));
    SL.Add('');
    OrdenarIOPoints(IOPoints);
    CatActual := catDI;
    HayCategoria := False;
    PrimerGrupo := True;
    for I := 0 to IOPoints.Count - 1 do
    begin
      IO := IOPoints[I];
      if (not HayCategoria) or (IO.Categoria <> CatActual) then
      begin
        if not PrimerGrupo then
          SL.Add('');
        PrimerGrupo := False;
        HayCategoria := True;
        CatActual := IO.Categoria;
        SL.Add(StringOfChar('-', 120));
        SL.Add(' ' + NombreCategoria(CatActual));
        SL.Add(StringOfChar('-', 120));
        SL.Add(Format(' %-4s %-28s %-10s %-35s %s', ['#', 'VARIABLE', 'TIPO', 'DIRECCION HW', 'COMENTARIO']));
        SL.Add(StringOfChar('-', 120));
      end;
      SL.Add(Format(' %-4d %-28s %-10s %-35s %s', [IO.OrdenFisico, IO.Variable, IO.Tipo, IO.CanalBit, IO.Comentario]));
    end;
    SL.Add('');
    GuardarTextoUTF8(NombreArchivo, SL.Text);
    if Assigned(LogCB) then
      LogCB(Format(' -> %s (%d puntos)', [ExtractFileName(NombreArchivo), IOPoints.Count]));
  finally
    SL.Free;
  end;
end;

procedure GenerarMapaIO_CSV(const NombreArchivo: string; IOPoints: TList<TIOPoint>; LogCB: TLogCallback);
var
  SL: TStringList;
  I: Integer;
  IO: TIOPoint;
begin
  SL := TStringList.Create;
  try
    SL.Add('Categoria;Variable;Tipo;Bus;Ubicacion;Slot;Canal_Bit;Direccion_Completa;Comentario');
    for I := 0 to IOPoints.Count - 1 do
    begin
      IO := IOPoints[I];
      SL.Add(Format('%s;%s;%s;%s;%s;%s;%s;%s;%s', [NombreCategoriaCorto(IO.Categoria), EscaparCSV(IO.Variable), EscaparCSV(IO.Tipo), EscaparCSV(IO.Bus), EscaparCSV(IO.Ubicacion),
        EscaparCSV(IO.Slot), EscaparCSV(IO.CanalBit), EscaparCSV(IO.DireccionFull), EscaparCSV(IO.Comentario)]));
    end;
    GuardarTextoUTF8(NombreArchivo, SL.Text);
    if Assigned(LogCB) then
      LogCB(Format(' -> %s (%d puntos)', [ExtractFileName(NombreArchivo), IOPoints.Count]));
  finally
    SL.Free;
  end;
end;

procedure GenerarEstructuraPOUs(const NombreArchivo: string; POUs: TList<TPOUInfo>; LogCB: TLogCallback);
var
  SL: TStringList;
  I, J: Integer;
  POU: TPOUInfo;
  PV: TPOUVar;
  ScopeActual, Flags: string;
  ContIN, ContOUT, ContVAR, ContEXT, ContRET: Integer;
begin
  SL := TStringList.Create;
  try
    SL.Add('================================================================');
    SL.Add(' ESTRUCTURA DE POUs');
    SL.Add(' Generado: ' + DateTimeToStr(Now));
    SL.Add('================================================================');
    SL.Add('');
    SL.Add(Format(' Total POUs: %d', [POUs.Count]));
    SL.Add('');
    for I := 0 to POUs.Count - 1 do
    begin
      POU := POUs[I];
      ContIN := 0;
      ContOUT := 0;
      ContVAR := 0;
      ContEXT := 0;
      ContRET := 0;
      for J := 0 to Length(POU.Variables) - 1 do
      begin
        if POU.Variables[J].ReadOnly and SameText(POU.Variables[J].Nombre, 'EN') then
          Continue;
        if POU.Variables[J].Scope = 'VAR_INPUT' then
          Inc(ContIN)
        else if POU.Variables[J].Scope = 'VAR_OUTPUT' then
          Inc(ContOUT)
        else if POU.Variables[J].Scope = 'VAR_EXTERNAL' then
          Inc(ContEXT)
        else if POU.Variables[J].Scope = 'RETURN' then
          Inc(ContRET)
        else
          Inc(ContVAR);
      end;
      SL.Add(StringOfChar('=', 70));
      SL.Add(Format(' %s [%s]', [POU.Nombre, POU.TipoPOU]));
      SL.Add(StringOfChar('-', 70));
      Flags := '';
      if ContIN > 0 then
        Flags := Flags + Format('VAR_INPUT:%d ', [ContIN]);
      if ContOUT > 0 then
        Flags := Flags + Format('VAR_OUTPUT:%d ', [ContOUT]);
      if ContVAR > 0 then
        Flags := Flags + Format('VAR:%d ', [ContVAR]);
      if ContEXT > 0 then
        Flags := Flags + Format('VAR_EXTERNAL:%d ', [ContEXT]);
      if ContRET > 0 then
        Flags := Flags + Format('RETURN:%d ', [ContRET]);
      if Flags <> '' then
        SL.Add(' Variables: ' + Trim(Flags))
      else
        SL.Add(' Variables: (ninguna)');
      if POU.Codigo <> '' then
        SL.Add(Format(' Codigo ST: %d lineas', [ContarLineas(POU.Codigo)]))
      else if Length(POU.Secciones) > 0 then
        SL.Add(' Secciones Ladder: ' + UnirTextos(POU.Secciones, ', '))
      else
        SL.Add(' Codigo: (Ladder/FBD)');
      if POU.InterfazCompilada <> '' then
        SL.Add(' Interfaz compilada: SI (.cxif2)');
      SL.Add(StringOfChar('-', 70));
      ScopeActual := '';
      for J := 0 to Length(POU.Variables) - 1 do
      begin
        PV := POU.Variables[J];
        if PV.ReadOnly and SameText(PV.Nombre, 'EN') then
          Continue;
        if PV.Scope <> ScopeActual then
        begin
          ScopeActual := PV.Scope;
          SL.Add('');
          SL.Add(' ' + ScopeActual);
          SL.Add(' ' + StringOfChar('-', 100));
          SL.Add(Format(' %-28s %-28s %-12s %s', ['NOMBRE', 'TIPO', 'FLAGS', 'COMENTARIO']));
          SL.Add(' ' + StringOfChar('-', 100));
        end;
        Flags := '';
        if PV.Retentiva then
          Flags := 'RET ';
        if PV.ValorInicial <> '' then
          Flags := Flags + 'IV=' + PV.ValorInicial + ' ';
        SL.Add(Format(' %-28s %-28s %-12s %s', [PV.Nombre, PV.Tipo, Trim(Flags), PV.Comentario]));
      end;
      SL.Add('');
    end;
    GuardarTextoUTF8(NombreArchivo, SL.Text);
    if Assigned(LogCB) then
      LogCB(Format(' -> %s (%d POUs)', [ExtractFileName(NombreArchivo), POUs.Count]));
  finally
    SL.Free;
  end;
end;

procedure GenerarConexionesFB(const NombreArchivo: string; Conexiones: TList<TFBConexion>; LogCB: TLogCallback);
var
  SL: TStringList;
  I: Integer;
  C: TFBConexion;
  FBActual: string;
begin
  SL := TStringList.Create;
  try
    SL.Add('================================================================');
    SL.Add(' CONEXIONES DE BLOQUES FUNCIONALES (LADDER/FBD)');
    SL.Add(' Generado: ' + DateTimeToStr(Now));
    SL.Add('================================================================');
    SL.Add('');
    FBActual := '';
    for I := 0 to Conexiones.Count - 1 do
    begin
      C := Conexiones[I];
      if C.NombreFB + C.Instancia <> FBActual then
      begin
        FBActual := C.NombreFB + C.Instancia;
        SL.Add('----------------------------------------------------------------');
        SL.Add(Format(' FB: %s (instancia: %s)', [C.NombreFB, C.Instancia]));
        SL.Add(Format(' Seccion: %s', [C.SeccionOrigen]));
        SL.Add('----------------------------------------------------------------');
        SL.Add(Format(' %-5s %-30s %-30s %s', ['DIR', 'PIN', 'TIPO', 'VARIABLE']));
        SL.Add(StringOfChar('-', 100));
      end;
      if C.VarConectada <> '' then
        SL.Add(Format(' %-5s %-30s %-30s <- %s', [C.Direccion, C.PinNombre, C.TipoPin, C.VarConectada]))
      else
        SL.Add(Format(' %-5s %-30s %-30s (sin conectar)', [C.Direccion, C.PinNombre, C.TipoPin]));
    end;
    SL.Add('');
    GuardarTextoUTF8(NombreArchivo, SL.Text);
    if Assigned(LogCB) then
      LogCB(Format(' -> %s (%d conexiones)', [ExtractFileName(NombreArchivo), Conexiones.Count]));
  finally
    SL.Free;
  end;
end;

procedure GenerarConfigPLC(const NombreArchivo: string; const Config: TPLCConfig; LogCB: TLogCallback);
var
  SL: TStringList;
begin
  SL := TStringList.Create;
  try
    SL.Add('================================================================');
    SL.Add(' CONFIGURACION DEL PLC');
    SL.Add(' Generado: ' + DateTimeToStr(Now));
    SL.Add('================================================================');
    SL.Add('');
    SL.Add(' HARDWARE');
    SL.Add(' --------');
    SL.Add(' Modelo CPU: ' + Config.Modelo);
    SL.Add(' Firmware: ' + Config.Version);
    if Config.CompileVersion <> '' then
      SL.Add(' Version compilador: ' + Config.CompileVersion);
    SL.Add('');
    SL.Add(' RED');
    SL.Add(' ---');
    SL.Add(' Direccion IP: ' + Config.IP);
    SL.Add(' Mascara subred: ' + Config.Mascara);
    SL.Add(' Gateway: ' + IfThen(Config.Gateway <> '', Config.Gateway, '(no configurado)'));
    SL.Add('');
    SL.Add(' TAREA PRINCIPAL');
    SL.Add(' ---------------');
    SL.Add(' Periodo: ' + Config.TaskPeriodo);
    SL.Add(' Prioridad: ' + Config.TaskPrioridad);
    SL.Add(' Sobretiempo: ' + Config.CycleOverrun);
    SL.Add(' Timeout: ' + Config.Timeout);
    SL.Add(' Programa: ' + Config.ProgramaAsociado);
    SL.Add('');
    SL.Add(' PROYECTO');
    SL.Add(' --------');
    SL.Add(' Autor: ' + Config.Autor);
    SL.Add(' Fecha creacion: ' + Config.FechaCreacion);
    SL.Add(' Ultima modific.: ' + Config.FechaModificacion);
    SL.Add(' Idioma: ' + Config.Idioma);
    SL.Add('');
    GuardarTextoUTF8(NombreArchivo, SL.Text);
    if Assigned(LogCB) then
      LogCB(Format(' -> %s', [ExtractFileName(NombreArchivo)]));
  finally
    SL.Free;
  end;
end;

// ===========================================================================
// ELIMINAR DUPLICADOS
// ===========================================================================

function PuntuarVariable(const V: TVarSysmac): Integer;
begin
  Result := 0;
  if V.Comentario <> '' then
    Inc(Result, 4);
  if V.DireccionRaw <> '' then
    Inc(Result, 2);
  if V.Tipo <> 'BOOL' then
    Inc(Result, 1);
  if V.ValorInicial <> '' then
    Inc(Result, 1);
  if V.Retentiva then
    Inc(Result, 1);
end;

procedure EliminarDuplicados(Variables: TList<TVarSysmac>);
var
  Vistos: TDictionary<string, Integer>;
  I, IdxExist: Integer;
  Clave: string;
begin
  Vistos := TDictionary<string, Integer>.Create;
  try
    I := 0;
    while I < Variables.Count do
    begin
      Clave := UpperCase(Variables[I].Variable);
      if Vistos.TryGetValue(Clave, IdxExist) then
      begin
        if PuntuarVariable(Variables[I]) > PuntuarVariable(Variables[IdxExist]) then
        begin
          Variables.Delete(IdxExist);
          Vistos.AddOrSetValue(Clave, I - 1);
        end
        else
          Variables.Delete(I);
        Continue;
      end;
      Vistos.Add(Clave, I);
      Inc(I);
    end;
  finally
    Vistos.Free;
  end;
end;

// ===========================================================================
// PROCEDIMIENTO PRINCIPAL
// ===========================================================================

procedure ExtraerDatosSysmac(const ArchivoSmc2, CarpetaSalida: string; Opciones: TOpcionesExtraccion; var Resultado: TResultadoExtraccion; LogCB: TLogCallback; ProgCB:
  TProgressCallback);
var
  Zip: TZipLector;
  Variables: TList<TVarSysmac>;
  IOPoints: TList<TIOPoint>;
  DUTs: TDictionary<string, TDUTInfo>;
  BloquesExtra: TStringList;
  POUs: TList<TPOUInfo>;
  Conexiones: TList<TFBConexion>;
  Config: TPLCConfig;
  OEMMap: TDictionary<string, TOEMEntry>;
  Interfaces: TDictionary<string, string>;
  VarsMap: TDictionary<string, TPOUVarArray>;
  CodeMap: TDictionary<string, string>;
  POUMap: TDictionary<string, TPOUInfo>;
  SeccionesMap: TDictionary<string, TStringList>;
  I, J: Integer;
  NombreArchivo, GUID: string;
  Contenido, LineaLimpia: string;
  LineasContenido: TStringList;
  VarRec: TVarSysmac;
  IOTemp: TIOPoint;
  Salida: string;
  POUVars: TPOUVarArray;
  CodigoST, SeccionNombre, NombrePOU: string;
  EsSLWD, EsJSON, EsST, EsXMLConfig: Boolean;
  OEMEntry: TOEMEntry;
  POUInfo: TPOUInfo;
  Key: string;
  ClavesPOU: TStringList;
  ListaSecciones: TStringList;
  FicheroSalida: string;

  procedure Log(const Msg: string);
  begin
    if Assigned(LogCB) then
      LogCB(Msg);
  end;

  procedure Prog(P: Integer);
  begin
    if Assigned(ProgCB) then
      ProgCB(P);
  end;

begin
  Resultado.Exito := False;
  Resultado.FicherosGenerados := TStringList.Create;
  FillChar(Config, SizeOf(Config), 0);
  Zip := nil;

  Salida := IncludeTrailingPathDelimiter(CarpetaSalida);
  if not ForceDirectories(Salida) then
  begin
    Resultado.MensajeError := 'No se puede crear la carpeta de salida: ' + Salida;
    Exit;
  end;

  Log('Iniciando extraccion de: ' + ExtractFileName(ArchivoSmc2));
  Prog(0);

  Variables := TList<TVarSysmac>.Create;
  IOPoints := TList<TIOPoint>.Create;
  DUTs := TDictionary<string, TDUTInfo>.Create;
  BloquesExtra := TStringList.Create;
  POUs := TList<TPOUInfo>.Create;
  Conexiones := TList<TFBConexion>.Create;
  OEMMap := TDictionary<string, TOEMEntry>.Create;
  Interfaces := TDictionary<string, string>.Create;
  VarsMap := TDictionary<string, TPOUVarArray>.Create;
  CodeMap := TDictionary<string, string>.Create;
  POUMap := TDictionary<string, TPOUInfo>.Create;
  SeccionesMap := TDictionary<string, TStringList>.Create;
  LineasContenido := TStringList.Create;
  try
    try
      Zip := TZipLector.Create(ArchivoSmc2, ['.xml', '.oem', '.manifest', '.nexbuildresults', '.zip']);
    except
      on E: Exception do
      begin
        Resultado.MensajeError := 'Archivo danado o no es ZIP: ' + E.Message;
        Exit;
      end;
    end;

    // ====== FASE 0: OEM + Metadatos ======
    Log('');
    Log('Fase 0: Leyendo metadatos del proyecto...');
    Prog(5);
    for I := 0 to Zip.Count - 1 do
    begin
      NombreArchivo := Zip.Nombre(I);
      if EndsWithText(NombreArchivo, '.oem') then
      begin
        Contenido := Zip.LeerTexto(NombreArchivo);
        ParsearOEM(Contenido, OEMMap);
        Log(Format(' OEM: %d entidades mapeadas', [OEMMap.Count]));
        ExtraerConfigPLC(Contenido, NombreArchivo, Config);
      end;
      if EndsWithText(NombreArchivo, '.manifest') then
        ExtraerConfigPLC(Zip.LeerTexto(NombreArchivo), NombreArchivo, Config);
      if EndsWithText(NombreArchivo, '.NexBuildResults') then
        ExtraerConfigPLC(Zip.LeerTexto(NombreArchivo), NombreArchivo, Config);
      if EndsWithText(NombreArchivo, '.zip') then
        ExtraerInterfacesCompiladas(Zip, NombreArchivo, Interfaces, LogCB);
    end;

    // Mostrar mapeo OEM
    for Key in OEMMap.Keys do
    begin
      OEMEntry := OEMMap[Key];
      if (OEMEntry.Rol = 'VARS') or (OEMEntry.Rol = 'CODE') then
        Log(Format(' %s %-8s -> %s [%s]', [Copy(Key, 1, 8), OEMEntry.Rol, OEMEntry.POUNombre, OEMEntry.POUTipo]));
    end;

    // ====== FASE 1: Extraer datos ======
    Log('');
    Log('Fase 1: Extrayendo datos...');
    Prog(15);
    for I := 0 to Zip.Count - 1 do
    begin
      NombreArchivo := Zip.Nombre(I);
      if not EndsWithText(NombreArchivo, '.xml') then
        Continue;
      if Zip.Count > 0 then
        Prog(15 + (I * 40) div Zip.Count);

      try
        Contenido := Zip.LeerTexto(NombreArchivo);
        GUID := ExtraerGUIDDeFichero(NombreArchivo);
        EsSLWD := ContainsText(Copy(Contenido, 1, 30), '[SLWD');
        EsJSON := ContainsText(Copy(Contenido, 1, 100), '"CLs"');
        EsST := ContainsText(Contenido, '<StructuredTextModel');
        EsXMLConfig := ContainsText(Contenido, 'NexCpuEipTcpIp') or ContainsText(Contenido, 'TaskExecutionCondition') or ContainsText(Contenido, '<SolutionModel>');

        if EsSLWD then
        begin
          LineasContenido.Text := Contenido;
          for J := 0 to LineasContenido.Count - 1 do
          begin
            LineaLimpia := Trim(LineasContenido[J]);
            if StartsWithStr(LineaLimpia, '++D=') then
              if ParsearLineaDatos(LineaLimpia, VarRec) then
                Variables.Add(VarRec);
          end;
          ParsearSLWD(Contenido, POUVars);
          if Length(POUVars) > 0 then
            VarsMap.AddOrSetValue(GUID, POUVars);
        end;

        if EsST then
        begin
          CodigoST := ExtraerCodigoSTTexto(Contenido);
          if CodigoST <> '' then
            CodeMap.AddOrSetValue(GUID, CodigoST);
        end;

        if EsJSON then
        begin
          SeccionNombre := GUID;
          if OEMMap.TryGetValue(GUID, OEMEntry) then
          begin
            if OEMEntry.SeccionNombre <> '' then
              SeccionNombre := OEMEntry.POUNombre + '/' + OEMEntry.SeccionNombre
            else
              SeccionNombre := OEMEntry.POUNombre;
          end;
          ExtraerLadderJSON(Contenido, BloquesExtra, Conexiones, SeccionNombre);
        end;

        if ContainsText(Contenido, 'BaseType="STRUCT"') then
          ExtraerDUTs(Contenido, DUTs);
        if EsXMLConfig then
          ExtraerConfigPLC(Contenido, NombreArchivo, Config);
      except
        on E: Exception do
          Log(Format(' AVISO: Error leyendo %s: %s', [NombreArchivo, E.Message]));
      end;
    end;
    FreeAndNil(Zip);

    // ====== FASE 2: Construir POUs ======
    Log('');
    Log('Fase 2: Construyendo POUs...');
    Prog(60);

    for Key in VarsMap.Keys do
    begin
      POUVars := VarsMap[Key];
      if OEMMap.TryGetValue(Key, OEMEntry) then
      begin
        NombrePOU := OEMEntry.POUNombre;
        if not POUMap.ContainsKey(NombrePOU) then
        begin
          LimpiarPOU(POUInfo);
          POUInfo.Nombre := NombrePOU;
          POUInfo.TipoPOU := OEMEntry.POUTipo;
          POUMap.Add(NombrePOU, POUInfo);
        end;
        POUInfo := POUMap[NombrePOU];
        POUInfo.Variables := POUVars;
        POUMap[NombrePOU] := POUInfo;
      end
      else
      begin
        NombrePOU := 'POU_' + Copy(Key, 1, 8);
        LimpiarPOU(POUInfo);
        POUInfo.Nombre := NombrePOU;
        POUInfo.TipoPOU := 'UNKNOWN';
        POUInfo.Variables := POUVars;
        POUMap.AddOrSetValue(NombrePOU, POUInfo);
      end;
      Log(Format(' VARS %s -> %s (%d vars)', [Copy(Key, 1, 8), NombrePOU, Length(POUVars)]));
    end;

    for Key in CodeMap.Keys do
    begin
      CodigoST := CodeMap[Key];
      if OEMMap.TryGetValue(Key, OEMEntry) then
      begin
        NombrePOU := OEMEntry.POUNombre;
        if POUMap.ContainsKey(NombrePOU) then
        begin
          POUInfo := POUMap[NombrePOU];
          if POUInfo.Codigo <> '' then
            POUInfo.Codigo := POUInfo.Codigo + sLineBreak + sLineBreak + CodigoST
          else
            POUInfo.Codigo := CodigoST;
          POUMap[NombrePOU] := POUInfo;
        end
        else
        begin
          LimpiarPOU(POUInfo);
          POUInfo.Nombre := NombrePOU;
          POUInfo.TipoPOU := OEMEntry.POUTipo;
          POUInfo.Codigo := CodigoST;
          POUMap.Add(NombrePOU, POUInfo);
        end;
        Log(Format(' CODE %s -> %s (%d chars)', [Copy(Key, 1, 8), NombrePOU, Length(CodigoST)]));
      end;
    end;

    for Key in OEMMap.Keys do
    begin
      OEMEntry := OEMMap[Key];
      if (OEMEntry.Rol = 'CODE') and (OEMEntry.SeccionNombre <> '') and (OEMEntry.SeccionNombre <> 'Cuerpo del programa') then
      begin
        if not SeccionesMap.ContainsKey(OEMEntry.POUNombre) then
          SeccionesMap.Add(OEMEntry.POUNombre, TStringList.Create);
        ListaSecciones := SeccionesMap[OEMEntry.POUNombre];
        if ListaSecciones.IndexOf(OEMEntry.SeccionNombre) < 0 then
          ListaSecciones.Add(OEMEntry.SeccionNombre);
      end;
    end;

    // Se modifica POUMap dentro del bucle: se itera sobre una copia de las claves
    ClavesPOU := TStringList.Create;
    try
      for Key in POUMap.Keys do
        ClavesPOU.Add(Key);
      for I := 0 to ClavesPOU.Count - 1 do
      begin
        Key := ClavesPOU[I];
        POUInfo := POUMap[Key];
        if Interfaces.ContainsKey(Key) then
          POUInfo.InterfazCompilada := Interfaces[Key];
        if SeccionesMap.ContainsKey(Key) then
        begin
          ListaSecciones := SeccionesMap[Key];
          SetLength(POUInfo.Secciones, ListaSecciones.Count);
          for J := 0 to ListaSecciones.Count - 1 do
            POUInfo.Secciones[J] := ListaSecciones[J];
        end;
        POUMap[Key] := POUInfo;
      end;
    finally
      ClavesPOU.Free;
    end;

    for Key in POUMap.Keys do
      POUs.Add(POUMap[Key]);

    // ====== POST-PROCESADO ======
    Prog(75);
    EliminarDuplicados(Variables);
    for I := 0 to Variables.Count - 1 do
      if ClasificarIO(Variables[I], IOTemp) then
        IOPoints.Add(IOTemp);

    OrdenarVariables(Variables);
    OrdenarPOUs(POUs);

    // ====== GENERAR FICHEROS ======
    Log('');
    Log('Generando ficheros de salida...');
    Prog(80);

    if Opciones.GenVariablesCSV then
    begin
      FicheroSalida := Salida + 'Variables_Sysmac.csv';
      GenerarCSV(FicheroSalida, Variables, LogCB);
      Resultado.FicherosGenerados.Add(FicheroSalida);
    end;
    if Opciones.GenCodigoFuente then
    begin
      FicheroSalida := Salida + 'Codigo_Fuente_Completo.txt';
      GenerarCodigoFuente(FicheroSalida, Variables, POUs, BloquesExtra, LogCB);
      Resultado.FicherosGenerados.Add(FicheroSalida);
    end;
    if Opciones.GenEstructurasDatos then
    begin
      FicheroSalida := Salida + 'Estructuras_Datos.txt';
      GenerarDUTs(FicheroSalida, DUTs, LogCB);
      Resultado.FicherosGenerados.Add(FicheroSalida);
    end;
    if Opciones.GenMapaIO_TXT then
    begin
      FicheroSalida := Salida + 'Mapa_IO_Hardware.txt';
      GenerarMapaIO_TXT(FicheroSalida, IOPoints, LogCB);
      Resultado.FicherosGenerados.Add(FicheroSalida);
    end;
    if Opciones.GenMapaIO_CSV then
    begin
      FicheroSalida := Salida + 'Mapa_IO_Hardware.csv';
      GenerarMapaIO_CSV(FicheroSalida, IOPoints, LogCB);
      Resultado.FicherosGenerados.Add(FicheroSalida);
    end;
    if Opciones.GenEstructuraPOUs then
    begin
      FicheroSalida := Salida + 'Estructura_POUs.txt';
      GenerarEstructuraPOUs(FicheroSalida, POUs, LogCB);
      Resultado.FicherosGenerados.Add(FicheroSalida);
    end;
    if Opciones.GenConexionesFB and (Conexiones.Count > 0) then
    begin
      FicheroSalida := Salida + 'Conexiones_FB.txt';
      GenerarConexionesFB(FicheroSalida, Conexiones, LogCB);
      Resultado.FicherosGenerados.Add(FicheroSalida);
    end;
    if Opciones.GenConfigPLC and (Config.Modelo <> '') then
    begin
      FicheroSalida := Salida + 'Configuracion_PLC.txt';
      GenerarConfigPLC(FicheroSalida, Config, LogCB);
      Resultado.FicherosGenerados.Add(FicheroSalida);
    end;

    Prog(100);
    Resultado.NumVariables := Variables.Count;
    Resultado.NumDUTs := DUTs.Count;
    Resultado.NumIO := IOPoints.Count;
    Resultado.NumPOUs := POUs.Count;
    Resultado.NumConexiones := Conexiones.Count;
    Resultado.NumInterfaces := Interfaces.Count;
    Resultado.Config := Config;
    Resultado.Exito := True;

    Log('');
    Log(Format('Extraccion completada: %d vars | %d DUTs | %d E/S | %d POUs | %d conex | %d interfaces', [Variables.Count, DUTs.Count, IOPoints.Count, POUs.Count, Conexiones.Count,
      Interfaces.Count]));

  finally
    for Key in SeccionesMap.Keys do
      SeccionesMap[Key].Free;
    SeccionesMap.Free;
    POUMap.Free;
    CodeMap.Free;
    VarsMap.Free;
    LineasContenido.Free;
    Interfaces.Free;
    OEMMap.Free;
    Zip.Free;
    Conexiones.Free;
    POUs.Free;
    DUTs.Free;
    BloquesExtra.Free;
    IOPoints.Free;
    Variables.Free;
  end;
end;

end.
