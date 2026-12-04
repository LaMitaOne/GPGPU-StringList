{*******************************************************************************
  uGPUStringList.pas v1.1 (full UTF-8 packing - lossless Unicode)

  Framework-independent GPU-accelerated TStringList drop-in replacement.
  Uses headless OpenGL 4.3 Compute Shaders (WGL 1x1 dummy window) for
  parallel substring search and exact deterministic IndexOf across
  arbitrary-length strings in VRAM.
  All text is packed as UTF-8 bytes: umlauts (aou + ss), EUR sign, accents,
  Cyrillic and emoji survive losslessly - no '?' fallback; the compute
  shader is unchanged (it always worked on raw bytes).
  Zero VCL/FMX dependencies.

  Author:  Lara Miriam Tamy Reschke / LaMitaOne
*******************************************************************************}
unit uGPUStringList;

interface

uses
  Winapi.Windows, Winapi.OpenGL, Winapi.OpenGLext,
  System.SysUtils, System.Classes, System.Diagnostics,
  System.Generics.Collections;

type
  TGPUStringList = class(TStringList)
  private
    FGPUDirty: Boolean;
    FGPUReady: Boolean;
    FGPUThreshold: Integer;
    FLastGpuTimeMs: Double;
    FLastUploadTimeMs: Double;

    FDummyWnd: HWND;
    FDC: HDC;
    FRC: HGLRC;
    FGLInitialized: Boolean;

    FProgram: GLuint;
    FCharSSBO: GLuint;
    FDescSSBO: GLuint;
    FResultSSBO: GLuint;
    FSearchSSBO: GLuint;

    FUploadedCount: Integer;
    FUploadedCaseSensitive: Boolean;
    FGPUOverflow: Boolean;

    FLocCount: GLint;
    FLocMode: GLint;
    FLocSearchLen: GLint;

    procedure InitHeadlessGL;
    procedure CleanupGL;
    function  CompileComputeShader(const ASource: string): GLuint;
    function  EnsureGLReady: Boolean;
    procedure SyncToGPU(ACaseSensitive: Boolean);
    class procedure PackText(const S: string; ACaseSensitive: Boolean;
      out Buf: TBytes; out ByteLen: Integer); static;
  protected
    procedure Changed; override;
  public
    constructor Create;
    destructor  Destroy; override;

    function IndexOf(const S: string): Integer; override;
    function IndexOfName(const Name: string): Integer; override;

    function FindAll(const ASubStr: string; ACaseSensitive: Boolean = False;
      AMaxResults: Integer = 50000): TArray<Integer>;
    function ContainsSubStr(const ASubStr: string;
      ACaseSensitive: Boolean = False): Boolean;

    procedure Clear; override;

    property GPUReady: Boolean read FGPUReady;
    property GPUThreshold: Integer read FGPUThreshold write FGPUThreshold;
    property LastGpuTimeMs: Double read FLastGpuTimeMs;
    property LastUploadTimeMs: Double read FLastUploadTimeMs;
  end;

implementation

const
  WGL_CONTEXT_MAJOR_VERSION_ARB = $2091;
  WGL_CONTEXT_MINOR_VERSION_ARB = $2092;
  WGL_CONTEXT_PROFILE_MASK_ARB  = $9126;
  WGL_CONTEXT_CORE_PROFILE_BIT_ARB = $00000001;
  GL_COMPUTE_SHADER         = $91B9;
  GL_SHADER_STORAGE_BUFFER  = $90D2;
  GL_SHADER_STORAGE_BARRIER_BIT = $00002000;
  GL_DYNAMIC_COPY           = $88EA;
  GL_DYNAMIC_DRAW           = $88E8;
  GL_STATIC_DRAW            = $88E4;
  MODE_INDEXOF = 0;
  MODE_FINDALL = 1;

  COMPUTE_SHADER_SRC =
    '#version 430 core'#10 +
    'layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;'#10 +
    'layout(std430, binding = 0) readonly buffer CharBuf { uint chars[]; };'#10 +
    'layout(std430, binding = 1) readonly buffer DescBuf { uvec2 descs[]; };'#10 +
    'layout(std430, binding = 2) coherent buffer ResultBuf {'#10 +
    '    uint resultCount;'#10 +
    '    uint maxOut;'#10 +
    '    int  bestIndex;'#10 +
    '    int  hitIndices[];'#10 +
    '};'#10 +
    'layout(std430, binding = 3) readonly buffer SearchBuf { uint searchChars[]; };'#10 +
    'uniform int  uCount;'#10 +
    'uniform int  uMode;'#10 +
    'uniform int  uSearchLen;'#10 +
    ''#10 +
    'uint getCharInPack(uint word, int idx) {'#10 +
    '    return (word >> uint((idx & 3) * 8)) & 0xFFu;'#10 +
    '}'#10 +
    'uint getChar(uint charOffsetBytes, int idx) {'#10 +
    '    uint wordIdx = (charOffsetBytes >> 2) + uint(idx >> 2);'#10 +
    '    return getCharInPack(chars[wordIdx], idx);'#10 +
    '}'#10 +
    'uint searchChar(int i) {'#10 +
    '    return getCharInPack(searchChars[uint(i) >> 2], i);'#10 +
    '}'#10 +
    'bool matchAt(uint charOffsetBytes, int pos, int len) {'#10 +
    '    for (int j = 0; j < len; ++j) {'#10 +
    '        if (getChar(charOffsetBytes, pos + j) != searchChar(j))'#10 +
    '            return false;'#10 +
    '    }'#10 +
    '    return true;'#10 +
    '}'#10 +
    'bool checkSubstring(uint charOffsetBytes, uint lineLen, int maxStart) {'#10 +
    '    if (uSearchLen == 0) return true;'#10 +
    '    if (int(lineLen) < uSearchLen) return false;'#10 +
    '    for (int s = 0; s <= maxStart; ++s) {'#10 +
    '        if (matchAt(charOffsetBytes, s, uSearchLen)) return true;'#10 +
    '    }'#10 +
    '    return false;'#10 +
    '}'#10 +
    'void main() {'#10 +
    '    uint idx = gl_GlobalInvocationID.x;'#10 +
    '    if (idx >= uint(uCount)) return;'#10 +
    '    uvec2 d = descs[idx];'#10 +
    '    uint charOffsetBytes = d.x;'#10 +
    '    uint lineLen = d.y;'#10 +
    '    if (uMode == 0) {'#10 +
    '        if (uSearchLen == 0) return;'#10 +
    '        if (int(lineLen) != uSearchLen) return;'#10 +
    '        if (!matchAt(charOffsetBytes, 0, uSearchLen)) return;'#10 +
    '        atomicMin(bestIndex, int(idx));'#10 +
    '    } else {'#10 +
    '        int maxStart = int(lineLen) - uSearchLen;'#10 +
    '        if (!checkSubstring(charOffsetBytes, lineLen, maxStart)) return;'#10 +
    '        uint slot = atomicAdd(resultCount, 1u);'#10 +
    '        if (slot < maxOut) hitIndices[slot] = int(idx);'#10 +
    '    }'#10 +
    '}';

type
  TwglCreateContextAttribsARB = function(hDC: HDC; hShareContext: HGLRC;
    const attribList: PInteger): HGLRC; stdcall;

{ TGPUStringList }

constructor TGPUStringList.Create;
begin
  inherited Create;
  FGPUDirty := True;
  FGPUReady := False;
  FGPUThreshold := 4096;
  FUploadedCount := -1;
  FUploadedCaseSensitive := False;
  FGPUOverflow := False;
end;

destructor TGPUStringList.Destroy;
begin
  CleanupGL;
  inherited;
end;

procedure TGPUStringList.Changed;
begin
  inherited Changed;
  FGPUDirty := True;
  FGPUOverflow := False;   // list changed -> re-evaluate the 1 GB guard
end;

procedure TGPUStringList.Clear;
begin
  inherited Clear;
  FGPUDirty := True;
  FGPUOverflow := False;
end;

procedure TGPUStringList.InitHeadlessGL;
const
  CTX_ATTRIBS: array[0..6] of Integer = (
    WGL_CONTEXT_MAJOR_VERSION_ARB, 4,
    WGL_CONTEXT_MINOR_VERSION_ARB, 3,
    WGL_CONTEXT_PROFILE_MASK_ARB, WGL_CONTEXT_CORE_PROFILE_BIT_ARB, 0);
var
  PFD: TPixelFormatDescriptor;
  PF: Integer;
  TempRC: HGLRC;
  CreateCtx: TwglCreateContextAttribsARB;
  Shader: GLuint;
begin
  FDummyWnd := CreateWindowEx(0, 'STATIC', 'GPUStringList',
    WS_POPUP, 0, 0, 1, 1, 0, 0, HInstance, nil);
  if FDummyWnd = 0 then Exit;

  FDC := GetDC(FDummyWnd);
  FillChar(PFD, SizeOf(PFD), 0);
  PFD.nSize := SizeOf(PFD);
  PFD.nVersion := 1;
  PFD.dwFlags := PFD_DRAW_TO_WINDOW or PFD_SUPPORT_OPENGL;
  PFD.iPixelType := PFD_TYPE_RGBA;
  PFD.cColorBits := 32;
  PF := ChoosePixelFormat(FDC, @PFD);
  SetPixelFormat(FDC, PF, @PFD);

  TempRC := wglCreateContext(FDC);
  wglMakeCurrent(FDC, TempRC);

  CreateCtx := TwglCreateContextAttribsARB(
    wglGetProcAddress('wglCreateContextAttribsARB'));
  if Assigned(CreateCtx) then
  begin
    FRC := CreateCtx(FDC, 0, @CTX_ATTRIBS);
    if FRC <> 0 then
    begin
      wglMakeCurrent(0, 0);
      wglDeleteContext(TempRC);
      wglMakeCurrent(FDC, FRC);
    end
    else
      FRC := TempRC;
  end
  else
    FRC := TempRC;

  InitOpenGLext;
  if (not Assigned(glDispatchCompute)) or (not Assigned(glBindBufferBase)) then
  begin
    CleanupGL;
    Exit;
  end;

  Shader := CompileComputeShader(COMPUTE_SHADER_SRC);
  FProgram := glCreateProgram();
  glAttachShader(FProgram, Shader);
  glLinkProgram(FProgram);
  glDeleteShader(Shader);

  FLocCount     := glGetUniformLocation(FProgram, 'uCount');
  FLocMode      := glGetUniformLocation(FProgram, 'uMode');
  FLocSearchLen := glGetUniformLocation(FProgram, 'uSearchLen');

  glGenBuffers(1, @FCharSSBO);
  glGenBuffers(1, @FDescSSBO);
  glGenBuffers(1, @FResultSSBO);
  glGenBuffers(1, @FSearchSSBO);

  FGLInitialized := True;
  FGPUReady := True;
end;

procedure TGPUStringList.CleanupGL;
begin
  if FRC <> 0 then
  begin
    wglMakeCurrent(FDC, FRC);
    if FCharSSBO   <> 0 then glDeleteBuffers(1, @FCharSSBO);
    if FDescSSBO   <> 0 then glDeleteBuffers(1, @FDescSSBO);
    if FResultSSBO <> 0 then glDeleteBuffers(1, @FResultSSBO);
    if FSearchSSBO <> 0 then glDeleteBuffers(1, @FSearchSSBO);
    if FProgram    <> 0 then glDeleteProgram(FProgram);
    wglMakeCurrent(0, 0);
    wglDeleteContext(FRC);
    FRC := 0;
  end;
  if (FDC <> 0) and (FDummyWnd <> 0) then ReleaseDC(FDummyWnd, FDC);
  if FDummyWnd <> 0 then DestroyWindow(FDummyWnd);
  FGLInitialized := False;
  FGPUReady := False;
end;

function TGPUStringList.CompileComputeShader(const ASource: string): GLuint;
var
  SrcAnsi: UTF8String;
  PSrc: PGLchar;
  Status, LogLen: GLint;
  LogBuf: TBytes;
begin
  Result := glCreateShader(GL_COMPUTE_SHADER);
  SrcAnsi := UTF8String(ASource);
  PSrc := PGLchar(SrcAnsi);
  glShaderSource(Result, 1, @PSrc, nil);
  glCompileShader(Result);
  glGetShaderiv(Result, GL_COMPILE_STATUS, @Status);
  if Status = 0 then
  begin
    glGetShaderiv(Result, GL_INFO_LOG_LENGTH, @LogLen);
    SetLength(LogBuf, LogLen);
    if LogLen > 0 then
      glGetShaderInfoLog(Result, LogLen, nil, Pointer(LogBuf));
    glDeleteShader(Result);
    raise Exception.Create('Compute Shader compile error: ' +
      TEncoding.UTF8.GetString(LogBuf));
  end;
end;

function TGPUStringList.EnsureGLReady: Boolean;
begin
  if not FGLInitialized then
    InitHeadlessGL;
  Result := FGLInitialized;
end;

class procedure TGPUStringList.PackText(const S: string;
  ACaseSensitive: Boolean; out Buf: TBytes; out ByteLen: Integer);
var
  PaddedLen: Integer;
begin
  // Full UTF-8 packing: every Unicode code point (umlauts, EUR sign,
  // accents, Cyrillic, emoji, ...) is encoded losslessly - no '?' fallback.
  // Case-insensitive queries fold via AnsiUpperCase, which maps 'a-umlaut'
  // -> 'A-umlaut', 'o-umlaut' -> 'O-umlaut', 'u-umlaut' -> 'U-umlaut',
  // 'e-acute' -> 'E-acute', so those match case-insensitively too.
  if ACaseSensitive then
    Buf := TEncoding.UTF8.GetBytes(S)
  else
    Buf := TEncoding.UTF8.GetBytes(AnsiUpperCase(S));
  ByteLen := Length(Buf);
  // Pad trailing bytes up to the next 4-byte boundary with 0 so the packed
  // uint words uploaded to the SSBO are fully defined.
  PaddedLen := ((ByteLen + 3) div 4) * 4;
  if PaddedLen = 0 then PaddedLen := 4;
  if PaddedLen > ByteLen then
  begin
    SetLength(Buf, PaddedLen);
    if ByteLen > 0 then
      FillChar(Buf[ByteLen], PaddedLen - ByteLen, 0)
    else
      FillChar(Buf[0], PaddedLen, 0);
  end;
end;

procedure TGPUStringList.SyncToGPU(ACaseSensitive: Boolean);
var
  DescBytes: TBytes;
  CharBytes: TBytes;
  Src: TBytes;
  I, Len, P, SrcLen: Integer;
  TotalBytes: Int64;
  T0: TStopwatch;
  OffLen: UInt64;
begin
  T0 := TStopwatch.StartNew;

  // First pass: compute exact UTF-8 byte lengths (case-folded when needed),
  // each rounded up to the next 4-byte boundary.
  TotalBytes := 0;
  for I := 0 to Count - 1 do
  begin
    if ACaseSensitive then
      Len := TEncoding.UTF8.GetByteCount(Strings[I])
    else
      Len := TEncoding.UTF8.GetByteCount(AnsiUpperCase(Strings[I]));
    Inc(TotalBytes, ((Len + 3) div 4) * 4);
  end;
  if TotalBytes = 0 then TotalBytes := 4;

  // 1 GB SSBO guard: if the packed character buffer would exceed 1 GB, mark
  // overflow and bail out; IndexOf/FindAll then fall back to the CPU scan,
  // so huge multi-GB files never overflow 32-bit buffer-size limits.
  if Int64(TotalBytes) > 1073741824 then
  begin
    FGPUOverflow := True;
    FUploadedCount := -1;
    Exit;
  end;

  SetLength(CharBytes, Integer(TotalBytes));
  FillChar(CharBytes[0], Integer(TotalBytes), 0);

  SetLength(DescBytes, Count * SizeOf(UInt64));

  P := 0;
  for I := 0 to Count - 1 do
  begin
    // Second pass: full UTF-8 packing - umlauts, EUR sign, accents,
    // Cyrillic and emoji all survive losslessly; case-insensitive mode
    // folds via AnsiUpperCase (a-umlaut -> A-umlaut, ...) so those match
    // case-insensitively too.
    if ACaseSensitive then
      Src := TEncoding.UTF8.GetBytes(Strings[I])
    else
      Src := TEncoding.UTF8.GetBytes(AnsiUpperCase(Strings[I]));
    SrcLen := Length(Src);
    if SrcLen > 0 then
      // System.Move on purpose: a bare Move would collide with
      // TStringList.Move.
      System.Move(Src[0], CharBytes[P], SrcLen);
    // Descriptor: low 32 = byte offset, high 32 = byte length (unpadded)
    OffLen := (UInt64(P) and $FFFFFFFF) or (UInt64(SrcLen) shl 32);
    PUInt64(@DescBytes[I * SizeOf(UInt64)])^ := OffLen;
    Inc(P, ((SrcLen + 3) div 4) * 4);
  end;

  wglMakeCurrent(FDC, FRC);

  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FCharSSBO);
  glBufferData(GL_SHADER_STORAGE_BUFFER, Integer(TotalBytes),
    Pointer(CharBytes), GL_STATIC_DRAW);

  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FDescSSBO);
  glBufferData(GL_SHADER_STORAGE_BUFFER, Count * SizeOf(UInt64),
    Pointer(DescBytes), GL_STATIC_DRAW);

  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);

  FUploadedCount := Count;
  FUploadedCaseSensitive := ACaseSensitive;
  FGPUDirty := False;
  FLastUploadTimeMs := T0.Elapsed.TotalMilliseconds;
end;

function TGPUStringList.IndexOf(const S: string): Integer;
var
  SLen, Groups: Integer;
  SearchBytes: TBytes;
  Best: Int32;
  T0: TStopwatch;
  CaseSens: Boolean;
  Zero, MaxOut: UInt32;
  BestInit: Int32;
  SearchUploadBytes: Integer;
begin
  Result := -1;
  if (Count < FGPUThreshold) or FGPUOverflow
    or ((not FGPUReady) and (not EnsureGLReady)) then
  begin
    Result := inherited IndexOf(S);
    Exit;
  end;

  CaseSens := CaseSensitive;
  if FGPUDirty or (FUploadedCaseSensitive <> CaseSens) then
    SyncToGPU(CaseSens);

  if S = '' then
  begin
    Result := inherited IndexOf(S);
    Exit;
  end;

  // Upload the UTF-8 search bytes into binding 3 - supports ANY string
  // length and any Unicode content (bytes, not UTF-16 code units).
  PackText(S, CaseSens, SearchBytes, SLen);
  SearchUploadBytes := ((SLen + 3) div 4) * 4;
  if SearchUploadBytes = 0 then SearchUploadBytes := 4;

  T0 := TStopwatch.StartNew;
  wglMakeCurrent(FDC, FRC);

  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FSearchSSBO);
  glBufferData(GL_SHADER_STORAGE_BUFFER, SearchUploadBytes,
    Pointer(SearchBytes), GL_DYNAMIC_DRAW);

  // Result SSBO layout (MODE_INDEXOF):
  //   [0]  uint resultCount  (unused)
  //   [4]  uint maxOut       (unused)
  //   [8]  int  bestIndex
  //   [12] int  hitIndices[] (unused in MODE_INDEXOF)
  Zero := 0;
  MaxOut := 0;
  BestInit := High(Int32);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FResultSSBO);
  glBufferData(GL_SHADER_STORAGE_BUFFER, 12, nil, GL_DYNAMIC_COPY);
  glBufferSubData(GL_SHADER_STORAGE_BUFFER, 0, 4, @Zero);
  glBufferSubData(GL_SHADER_STORAGE_BUFFER, 4, 4, @MaxOut);
  glBufferSubData(GL_SHADER_STORAGE_BUFFER, 8, 4, @BestInit);

  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 0, FCharSSBO);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 1, FDescSSBO);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 2, FResultSSBO);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 3, FSearchSSBO);

  glUseProgram(FProgram);
  glUniform1i(FLocCount, FUploadedCount);
  glUniform1i(FLocMode, MODE_INDEXOF);
  glUniform1i(FLocSearchLen, SLen);

  Groups := (FUploadedCount + 255) div 256;
  glDispatchCompute(Groups, 1, 1);
  glMemoryBarrier(GL_SHADER_STORAGE_BARRIER_BIT);

  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FResultSSBO);
  glGetBufferSubData(GL_SHADER_STORAGE_BUFFER, 8, 4, @Best);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
  glUseProgram(0);

  FLastGpuTimeMs := T0.Elapsed.TotalMilliseconds;

  if (Best = High(Int32)) or (Best < 0) or (Best >= Count) then
    Result := -1
  else
  begin
    // Shader already enforced exact full-line length equality and byte match.
    // Final defensive equality check for non-ASCII edge cases.
    if CaseSens then
    begin
      if Strings[Best] = S then
        Result := Best
      else
        Result := inherited IndexOf(S);
    end
    else
    begin
      // Fold with the same AnsiUpperCase the GPU packing used, so a
      // correctly found umlaut match is never spuriously rejected.
      if AnsiUpperCase(Strings[Best]) = AnsiUpperCase(S) then
        Result := Best
      else
        Result := inherited IndexOf(S);
    end;
  end;
end;

function TGPUStringList.IndexOfName(const Name: string): Integer;
begin
  Result := inherited IndexOfName(Name);
end;

function TGPUStringList.FindAll(const ASubStr: string;
  ACaseSensitive: Boolean; AMaxResults: Integer): TArray<Integer>;
var
  SLen, Groups, I, CopyCount, OutBytes: Integer;
  SearchBytes: TBytes;
  SearchUploadBytes: Integer;
  Cnt: UInt32;
  T0: TStopwatch;
  Zero, MaxOut: UInt32;
  BestInit: Int32;
begin
  Result := nil;
  if (ASubStr = '') or (Count = 0) then Exit;

  if (Count < FGPUThreshold) or FGPUOverflow
    or ((not FGPUReady) and (not EnsureGLReady)) then
  begin
    var Res: TArray<Integer> := nil;
    for I := 0 to Count - 1 do
    begin
      if ACaseSensitive then
      begin
        if Pos(ASubStr, Strings[I]) > 0 then
        begin
          if Length(Res) >= AMaxResults then Break;
          SetLength(Res, Length(Res) + 1);
          Res[High(Res)] := I;
        end;
      end
      else
      begin
        // AnsiUpperCase: Unicode-aware folding (a-umlaut -> A-umlaut ...),
        // consistent with what the GPU path does.
        if Pos(AnsiUpperCase(ASubStr), AnsiUpperCase(Strings[I])) > 0 then
        begin
          if Length(Res) >= AMaxResults then Break;
          SetLength(Res, Length(Res) + 1);
          Res[High(Res)] := I;
        end;
      end;
    end;
    Result := Res;
    Exit;
  end;

  if FGPUDirty or (FUploadedCaseSensitive <> ACaseSensitive) then
    SyncToGPU(ACaseSensitive);

  PackText(ASubStr, ACaseSensitive, SearchBytes, SLen);
  SearchUploadBytes := ((SLen + 3) div 4) * 4;
  if SearchUploadBytes = 0 then SearchUploadBytes := 4;

  T0 := TStopwatch.StartNew;
  wglMakeCurrent(FDC, FRC);

  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FSearchSSBO);
  glBufferData(GL_SHADER_STORAGE_BUFFER, SearchUploadBytes,
    Pointer(SearchBytes), GL_DYNAMIC_DRAW);

  // Layout: [count(4)][maxOut(4)][bestIndex(4)][hits: maxOut*4]
  OutBytes := 12 + AMaxResults * 4;
  Zero := 0;
  MaxOut := UInt32(AMaxResults);
  BestInit := High(Int32);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FResultSSBO);
  glBufferData(GL_SHADER_STORAGE_BUFFER, OutBytes, nil, GL_DYNAMIC_COPY);
  glBufferSubData(GL_SHADER_STORAGE_BUFFER, 0, 4, @Zero);
  glBufferSubData(GL_SHADER_STORAGE_BUFFER, 4, 4, @MaxOut);
  glBufferSubData(GL_SHADER_STORAGE_BUFFER, 8, 4, @BestInit);

  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 0, FCharSSBO);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 1, FDescSSBO);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 2, FResultSSBO);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 3, FSearchSSBO);

  glUseProgram(FProgram);
  glUniform1i(FLocCount, FUploadedCount);
  glUniform1i(FLocMode, MODE_FINDALL);
  glUniform1i(FLocSearchLen, SLen);

  Groups := (FUploadedCount + 255) div 256;
  glDispatchCompute(Groups, 1, 1);
  glMemoryBarrier(GL_SHADER_STORAGE_BARRIER_BIT);

  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FResultSSBO);
  glGetBufferSubData(GL_SHADER_STORAGE_BUFFER, 0, 4, @Cnt);
  CopyCount := Integer(Cnt);
  if CopyCount > AMaxResults then
    CopyCount := AMaxResults;
  if CopyCount > 0 then
  begin
    SetLength(Result, CopyCount);
    glGetBufferSubData(GL_SHADER_STORAGE_BUFFER, 12,
      CopyCount * SizeOf(Int32), Pointer(Result));
  end
  else
    SetLength(Result, 0);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
  glUseProgram(0);

  FLastGpuTimeMs := T0.Elapsed.TotalMilliseconds;

  // Deterministic sorted results: GPU atomicAdd slots are filled in
  // arbitrary invocation order, so sort ascending - exactly like a CPU
  // scan would return them.
  TArray.Sort<Integer>(Result);
end;

function TGPUStringList.ContainsSubStr(const ASubStr: string;
  ACaseSensitive: Boolean): Boolean;
var
  R: TArray<Integer>;
begin
  R := FindAll(ASubStr, ACaseSensitive, 1);
  Result := (R <> nil) and (Length(R) > 0);
end;

end.
