unit uGPULogFilter;

{ ============================================================================
  GPGPU-LogFileSearch — Headless OpenGL 4.3 Compute Shader Log Search Engine
  ----------------------------------------------------------------------------
  Author   : Lara Miriam Tamy del Fabro (LaMitaOne)
  License  : MIT
  ----------------------------------------------------------------------------
  Zero-dependency OpenGL 4.3 Compute Shader engine for searching millions of
  server/application log lines (~100-500+ MB) in just a few milliseconds.

  Memory Layout (std430, 64 bytes per log line):
  - LineNo       : uint (4 bytes) -> 1-based line number
  - Level        : uint (4 bytes) -> 1=INFO, 2=WARN, 3=ERROR, 4=FATAL
  - TimestampSec : uint (4 bytes) -> Seconds since midnight (0..86399)
  - Reserved     : uint (4 bytes) -> std430 alignment padding
  - Text[12]     : uint[12] (48 bytes) -> Up to 48 uppercase ASCII chars
  ============================================================================ }

interface

uses
  Winapi.Windows, Winapi.OpenGL, Winapi.OpenGLext, System.SysUtils,
  System.Classes, System.Math, System.Diagnostics;

const
  LOG_LVL_ALL = 0;
  LOG_LVL_INFO = 1;
  LOG_LVL_WARN = 2;
  LOG_LVL_ERROR = 3;
  LOG_LVL_FATAL = 4;

type
  TGpuLogLine = packed record
    LineNo: UInt32;
    Level: UInt32;
    TimestampSec: UInt32;
    Reserved: UInt32;
    Text: array[0..11] of UInt32; // 48 uppercase ASCII characters
  end;

  PGpuLogLine = ^TGpuLogLine;

  TLogGPUFilter = class
  private
    FWnd: HWND;
    FDC: HDC;
    FRC: HGLRC;
    FProgram: GLuint;
    FSSBOIn: GLuint;
    FSSBOOut: GLuint;
    FAtomicBuf: GLuint;

    FMaxLines: Integer;
    FLineCount: Integer;
    FLines: TArray<TGpuLogLine>;
    FRawPreview: TArray<string>;

    // Uniform locations
    uCountLoc: GLint;
    uMinLevelLoc: GLint;
    uTimeFromLoc: GLint;
    uTimeToLoc: GLint;
    uQueryLenLoc: GLint;
    uQueryLoc: GLint;

    procedure InitHeadlessGL;
    procedure CleanupGL;
    function CompileComputeShader(const ASrc: string): GLuint;
    class procedure PackUpper48(const S: string; var Dest: array of UInt32); static;
    class function ParseLevel(const S: string): UInt32; static;
    class function ParseTimeSec(const S: string): UInt32; static;
    procedure UploadToVRAM;
  public
    constructor Create(AMaxLines: Integer = 5000000);
    destructor Destroy; override;

    /// <summary>Loads an existing .log / .txt file from disk into VRAM.</summary>
    function LoadFromFile(const AFileName: string; out ALoadMS: Double; out ABytesRead: Int64): Integer;

    /// <summary>Generates realistic synthetic server logs in RAM and uploads to VRAM.</summary>
    function GenerateSyntheticLogs(ACount: Integer; out AGenMS: Double; out ASimulatedBytes: Int64): Integer;

    /// <summary>Dispatches the OpenGL 4.3 Compute Shader across all loaded lines.</summary>
    function Filter(const AQuery: string; AMinLevel: UInt32; ATimeFromSec, ATimeToSec: UInt32; out ATotalMatches: Integer; out AGpuMS: Double): TArray<UInt32>;

    function GetPreviewLine(ALineIndex0: Integer): string;
    property LineCount: Integer read FLineCount;
    property MaxLines: Integer read FMaxLines;
  end;

implementation

const
  LOG_COMPUTE_SHADER_SRC = '#version 430 core'#10 + 'layout(local_size_x = 256) in;'#10 + ''#10 + 'struct LogLine {'#10 + '  uint lineNo;'#10 + '  uint level;'#10 + '  uint timestampSec;'#10 + '  uint reserved;'#10 + '  uint text[12];'#10 + '};'#10 + ''#10 + 'layout(std430, binding = 0) readonly buffer InBuffer {'#10 + '  LogLine lines[];'#10 + '};'#10 + ''#10 + 'layout(std430, binding = 1) writeonly buffer OutBuffer {'#10 + '  uint matchedIndices[];'#10 + '};'#10 + ''#10 +
    'layout(binding = 2, offset = 0) uniform atomic_uint matchCounter;'#10 + ''#10 + 'uniform uint uCount;'#10 + 'uniform uint uMinLevel;'#10 + 'uniform uint uTimeFrom;'#10 + 'uniform uint uTimeTo;'#10 + 'uniform int  uQueryLen;'#10 + 'uniform uint uQuery[12];'#10 + ''#10 + 'uint getChar(uint text[12], int pos) {'#10 + '  uint word = text[pos >> 2];'#10 + '  uint shift = (uint(pos) & 3u) * 8u;'#10 + '  return (word >> shift) & 0xFFu;'#10 + '}'#10 + ''#10 + 'uint getQueryChar(int pos) {'#10 +
    '  uint word = uQuery[pos >> 2];'#10 + '  uint shift = (uint(pos) & 3u) * 8u;'#10 + '  return (word >> shift) & 0xFFu;'#10 + '}'#10 + ''#10 + 'void main() {'#10 + '  uint idx = gl_GlobalInvocationID.x;'#10 + '  if (idx >= uCount) return;'#10 + ''#10 + '  LogLine row = lines[idx];'#10 + ''#10 + '  if (uMinLevel > 0u && row.level < uMinLevel) return;'#10 + '  if (row.timestampSec < uTimeFrom || row.timestampSec > uTimeTo) return;'#10 + ''#10 + '  if (uQueryLen > 0) {'#10 + '    bool found = false;'#10 +
    '    int maxStart = 48 - uQueryLen;'#10 + '    uint firstQ = getQueryChar(0);'#10 + '    for (int i = 0; i <= maxStart; ++i) {'#10 + '      uint c = getChar(row.text, i);'#10 + '      if (c == 0u) break;'#10 + '      if (c == firstQ) {'#10 + '        bool ok = true;'#10 + '        for (int j = 1; j < uQueryLen; ++j) {'#10 + '          if (getChar(row.text, i + j) != getQueryChar(j)) {'#10 + '            ok = false;'#10 + '            break;'#10 + '          }'#10 + '        }'#10 + '        if (ok) { found = true; break; }'#10 + '      }'#10 + '    }'#10 + '    if (!found) return;'#10 + '  }'#10 + ''#10 + '  uint outSlot = atomicCounterIncrement(matchCounter);'#10 + '  matchedIndices[outSlot] = idx;'#10 + '}';

type
  PFNWGLCREATECONTEXTATTRIBSARBPROC = function(hDC: HDC; hShareContext: HGLRC; const attribList: PGLint): HGLRC; stdcall;

const
  WGL_CONTEXT_MAJOR_VERSION_ARB = $2091;
  WGL_CONTEXT_MINOR_VERSION_ARB = $2092;
  WGL_CONTEXT_PROFILE_MASK_ARB = $9126;
  WGL_CONTEXT_CORE_PROFILE_BIT_ARB = $00000001;

{ TLogGPUFilter }

constructor TLogGPUFilter.Create(AMaxLines: Integer);
begin
  inherited Create;
  FMaxLines := Max(1024, AMaxLines);
  InitHeadlessGL;
end;

destructor TLogGPUFilter.Destroy;
begin
  CleanupGL;
  inherited;
end;

procedure TLogGPUFilter.InitHeadlessGL;
var
  PFD: TPixelFormatDescriptor;
  PF: Integer;
  TempRC: HGLRC;
  wglCreateContextAttribsARB: PFNWGLCREATECONTEXTATTRIBSARBPROC;
  Attribs: array[0..6] of GLint;
  ZeroVal: GLuint;
begin
  FWnd := CreateWindowEx(0, 'STATIC', 'GPGPU_Log_Headless', WS_POPUP, 0, 0, 1, 1, 0, 0, HInstance, nil);
  if FWnd = 0 then
    raise Exception.Create('Failed to create headless window.');

  FDC := GetDC(FWnd);
  FillChar(PFD, SizeOf(PFD), 0);
  PFD.nSize := SizeOf(PFD);
  PFD.nVersion := 1;
  PFD.dwFlags := PFD_DRAW_TO_WINDOW or PFD_SUPPORT_OPENGL;
  PFD.iPixelType := PFD_TYPE_RGBA;
  PFD.cColorBits := 32;

  PF := ChoosePixelFormat(FDC, @PFD);
  if (PF = 0) or (not SetPixelFormat(FDC, PF, @PFD)) then
    raise Exception.Create('SetPixelFormat failed.');

  TempRC := wglCreateContext(FDC);
  if TempRC = 0 then
    raise Exception.Create('wglCreateContext failed.');
  wglMakeCurrent(FDC, TempRC);

  @wglCreateContextAttribsARB := wglGetProcAddress('wglCreateContextAttribsARB');
  if Assigned(wglCreateContextAttribsARB) then
  begin
    Attribs[0] := WGL_CONTEXT_MAJOR_VERSION_ARB;
    Attribs[1] := 4;
    Attribs[2] := WGL_CONTEXT_MINOR_VERSION_ARB;
    Attribs[3] := 3;
    Attribs[4] := WGL_CONTEXT_PROFILE_MASK_ARB;
    Attribs[5] := WGL_CONTEXT_CORE_PROFILE_BIT_ARB;
    Attribs[6] := 0;
    FRC := wglCreateContextAttribsARB(FDC, 0, @Attribs[0]);
    if FRC <> 0 then
    begin
      wglMakeCurrent(FDC, FRC);
      wglDeleteContext(TempRC);
    end
    else
      FRC := TempRC;
  end
  else
    FRC := TempRC;

  InitOpenGLext;

  FProgram := CompileComputeShader(LOG_COMPUTE_SHADER_SRC);
  uCountLoc := glGetUniformLocation(FProgram, 'uCount');
  uMinLevelLoc := glGetUniformLocation(FProgram, 'uMinLevel');
  uTimeFromLoc := glGetUniformLocation(FProgram, 'uTimeFrom');
  uTimeToLoc := glGetUniformLocation(FProgram, 'uTimeTo');
  uQueryLenLoc := glGetUniformLocation(FProgram, 'uQueryLen');
  uQueryLoc := glGetUniformLocation(FProgram, 'uQuery');

  glGenBuffers(1, @FSSBOIn);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FSSBOIn);
  glBufferData(GL_SHADER_STORAGE_BUFFER, Int64(FMaxLines) * SizeOf(TGpuLogLine), nil, GL_DYNAMIC_DRAW);

  glGenBuffers(1, @FSSBOOut);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FSSBOOut);
  glBufferData(GL_SHADER_STORAGE_BUFFER, Int64(FMaxLines) * SizeOf(UInt32), nil, GL_DYNAMIC_READ);

  ZeroVal := 0;
  glGenBuffers(1, @FAtomicBuf);
  glBindBuffer(GL_ATOMIC_COUNTER_BUFFER, FAtomicBuf);
  glBufferData(GL_ATOMIC_COUNTER_BUFFER, SizeOf(GLuint), @ZeroVal, GL_DYNAMIC_DRAW);

  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
  glBindBuffer(GL_ATOMIC_COUNTER_BUFFER, 0);
end;

procedure TLogGPUFilter.CleanupGL;
begin
  if FRC <> 0 then
  begin
    wglMakeCurrent(FDC, FRC);
    if FSSBOIn <> 0 then
      glDeleteBuffers(1, @FSSBOIn);
    if FSSBOOut <> 0 then
      glDeleteBuffers(1, @FSSBOOut);
    if FAtomicBuf <> 0 then
      glDeleteBuffers(1, @FAtomicBuf);
    if FProgram <> 0 then
      glDeleteProgram(FProgram);
    wglMakeCurrent(0, 0);
    wglDeleteContext(FRC);
  end;
  if (FWnd <> 0) and (FDC <> 0) then
    ReleaseDC(FWnd, FDC);
  if FWnd <> 0 then
    DestroyWindow(FWnd);
end;

function TLogGPUFilter.CompileComputeShader(const ASrc: string): GLuint;
var
  Shader: GLuint;
  SrcUtf8: UTF8String;
  PSrc: PGLchar;
  Status, LogLen: GLint;
  LogBuf: TBytes;
begin
  Shader := glCreateShader(GL_COMPUTE_SHADER);
  SrcUtf8 := UTF8String(ASrc);
  PSrc := PGLchar(SrcUtf8);
  glShaderSource(Shader, 1, @PSrc, nil);
  glCompileShader(Shader);

  glGetShaderiv(Shader, GL_COMPILE_STATUS, @Status);
  if Status = GL_FALSE then
  begin
    glGetShaderiv(Shader, GL_INFO_LOG_LENGTH, @LogLen);
    SetLength(LogBuf, LogLen + 1);
    glGetShaderInfoLog(Shader, LogLen, nil, @LogBuf[0]);
    glDeleteShader(Shader);
    raise Exception.Create('Compute shader compile error: ' + string(TEncoding.UTF8.GetString(LogBuf)));
  end;
  Result := glCreateProgram;
  glAttachShader(Result, Shader);
  glLinkProgram(Result);
  glDeleteShader(Shader);
  glGetProgramiv(Result, GL_LINK_STATUS, @Status);
  if Status = GL_FALSE then
  begin
    glGetProgramiv(Result, GL_INFO_LOG_LENGTH, @LogLen);
    SetLength(LogBuf, LogLen + 1);
    glGetProgramInfoLog(Result, LogLen, nil, @LogBuf[0]);
    glDeleteProgram(Result);
    raise Exception.Create('Compute shader link error: ' + string(TEncoding.UTF8.GetString(LogBuf)));
  end;
end;

class procedure TLogGPUFilter.PackUpper48(const S: string; var Dest: array of UInt32);
var
  I, Len, WordIdx, Shift: Integer;
  Ch: Char;
  B: Byte;
begin
  FillChar(Dest[0], 12 * SizeOf(UInt32), 0);
  Len := Min(48, Length(S));
  for I := 1 to Len do
  begin
    Ch := S[I];
    if (Ch >= 'a') and (Ch <= 'z') then
      B := Ord(Ch) - 32
    else if Ord(Ch) <= 127 then
      B := Ord(Ch)
    else
      B := Ord('?');
    WordIdx := (I - 1) shr 2;
    Shift := ((I - 1) and 3) * 8;
    Dest[WordIdx] := Dest[WordIdx] or (UInt32(B) shl Shift);
  end;
end;

class function TLogGPUFilter.ParseLevel(const S: string): UInt32;
begin
  if Pos('[FATAL]', S) > 0 then
    Exit(LOG_LVL_FATAL);
  if Pos('[ERROR]', S) > 0 then
    Exit(LOG_LVL_ERROR);
  if Pos('[WARN]', S) > 0 then
    Exit(LOG_LVL_WARN);
  if Pos('[INFO]', S) > 0 then
    Exit(LOG_LVL_INFO);
// Fallback substring scan for unbracketed levels
  if Pos('FATAL', S) > 0 then
    Exit(LOG_LVL_FATAL);
  if Pos('ERROR', S) > 0 then
    Exit(LOG_LVL_ERROR);
  if Pos('WARN', S) > 0 then
    Exit(LOG_LVL_WARN);
  Result := LOG_LVL_INFO;
end;

class function TLogGPUFilter.ParseTimeSec(const S: string): UInt32;
var
  P, H, M, Sec: Integer;
begin
// Looks for HH:MM:SS anywhere in the first 32 characters
  for P := 1 to Min(25, Length(S) - 7) do
  begin
    if (S[P + 2] = ':') and (S[P + 5] = ':') and CharInSet(S[P], ['0'..'2']) and CharInSet(S[P + 1], ['0'..'9']) and CharInSet(S[P + 3], ['0'..'5']) and CharInSet(S[P + 4], ['0'..'9']) and CharInSet(S[P + 6], ['0'..'5']) and CharInSet(S[P + 7], ['0'..'9']) then
    begin
      H := (Ord(S[P]) - 48) * 10 + (Ord(S[P + 1]) - 48);
      M := (Ord(S[P + 3]) - 48) * 10 + (Ord(S[P + 4]) - 48);
      Sec := (Ord(S[P + 6]) - 48) * 10 + (Ord(S[P + 7]) - 48);
      if (H < 24) and (M < 60) and (Sec < 60) then
        Exit(UInt32(H * 3600 + M * 60 + Sec));
    end;
  end;
  Result := 0;
end;

procedure TLogGPUFilter.UploadToVRAM;
begin
  if FLineCount <= 0 then
    Exit;
  wglMakeCurrent(FDC, FRC);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FSSBOIn);
  glBufferSubData(GL_SHADER_STORAGE_BUFFER, 0, Int64(FLineCount) * SizeOf(TGpuLogLine), @FLines[0]);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
  glFinish;
end;

function TLogGPUFilter.LoadFromFile(const AFileName: string; out ALoadMS: Double; out ABytesRead: Int64): Integer;
var
  SW: TStopwatch;
  Reader: TStreamReader;
  Line, Payload: string;
  Idx, MsgPos: Integer;
begin
  SW := TStopwatch.StartNew;
  ABytesRead := 0;
  SetLength(FLines, FMaxLines);
  SetLength(FRawPreview, FMaxLines);
  Idx := 0;
  Reader := TStreamReader.Create(AFileName, TEncoding.UTF8, True, 65536);
  try
    while (not Reader.EndOfStream) and (Idx < FMaxLines) do
    begin
      Line := Reader.ReadLine;
      Inc(ABytesRead, Length(Line) + 2);
      if Line = '' then
        Continue;
      FRawPreview[Idx] := Line;
      FLines[Idx].LineNo := UInt32(Idx + 1);
      FLines[Idx].Level := ParseLevel(Line);
      FLines[Idx].TimestampSec := ParseTimeSec(Line);
      FLines[Idx].Reserved := 0;
// Strip leading timestamp/level prefix so full 48 chars hold the payload
      MsgPos := Pos('] ', Line);
      if (MsgPos > 0) and (MsgPos < 36) then
        Payload := Copy(Line, MsgPos + 2, 48)
      else
        Payload := Line;
      PackUpper48(Payload, FLines[Idx].Text);
      Inc(Idx);
    end;
  finally
    Reader.Free;
  end;
  FLineCount := Idx;
  SetLength(FLines, FLineCount);
  SetLength(FRawPreview, FLineCount);
  UploadToVRAM;
  SW.Stop;
  ALoadMS := SW.Elapsed.TotalMilliseconds;
  Result := FLineCount;
end;

function TLogGPUFilter.GenerateSyntheticLogs(ACount: Integer; out AGenMS: Double; out ASimulatedBytes: Int64): Integer;
const
  LEVELS: array[0..9] of string = ('INFO', 'INFO', 'INFO', 'INFO', 'INFO', 'INFO', 'WARN', 'WARN', 'ERROR', 'FATAL');
  MODULES: array[0..7] of string = ('AuthService', 'ComputePool', 'NetSocket', 'StorageEngine', 'CacheNode', 'QueryPlanner', 'ShaderWorker', 'SessionMgr');
  MESSAGES: array[0..9] of string = ('Request completed in 4.2ms from 10.24.18.92', 'Heartbeat ACK received from worker node #07', 'Connection timeout after 5000ms on 192.168.1.44', 'Cache miss for key user_session_8841290', 'SSBO buffer commit flushed 2048 blocks cleanly', 'Retrying deadlocked transaction on shard_03', 'Unhandled exception in OpenGL dispatch queue!', 'Memory pressure high: free pool below 12%', 'Client handshake verified TLS 1.3 cipher suite', 'Disk I/O latency spike 148ms on NVMe volume 0');
var
  SW: TStopwatch;
  I, LvlIdx, H, M, S: Integer;
  Sec: UInt32;
  FullLine, Payload: string;
begin
  SW := TStopwatch.StartNew;
  FLineCount := EnsureRange(ACount, 1, FMaxLines);
  SetLength(FLines, FLineCount);
  SetLength(FRawPreview, FLineCount);
  ASimulatedBytes := 0;
  RandSeed := 421337;
  for I := 0 to FLineCount - 1 do
  begin
    Sec := UInt32((Int64(I) * 86400) div FLineCount);
    H := Sec div 3600;
    M := (Sec mod 3600) div 60;
    S := Sec mod 60;
    LvlIdx := Random(10);
    Payload := Format('[%s] %s (seq=%d)', [MODULES[I and 7], MESSAGES[(I + LvlIdx) mod 10], I + 1]);
    FullLine := Format('2026-12-01 %.2d:%.2d:%.2d [%-5s] %s', [H, M, S, LEVELS[LvlIdx], Payload]);
    Inc(ASimulatedBytes, Length(FullLine) + 2);
    FRawPreview[I] := FullLine;
    FLines[I].LineNo := UInt32(I + 1);
    case LvlIdx of
      0..5:
        FLines[I].Level := LOG_LVL_INFO;
      6..7:
        FLines[I].Level := LOG_LVL_WARN;
      8:
        FLines[I].Level := LOG_LVL_ERROR;
    else
      FLines[I].Level := LOG_LVL_FATAL;
    end;
    FLines[I].TimestampSec := Sec;
    FLines[I].Reserved := 0;
    PackUpper48(Payload, FLines[I].Text);
  end;
  UploadToVRAM;
  SW.Stop;
  AGenMS := SW.Elapsed.TotalMilliseconds;
  Result := FLineCount;
end;

function TLogGPUFilter.Filter(const AQuery: string; AMinLevel: UInt32; ATimeFromSec, ATimeToSec: UInt32; out ATotalMatches: Integer; out AGpuMS: Double): TArray<UInt32>;
var
  SW: TStopwatch;
  ZeroVal: GLuint;
  QPacked: array[0..11] of UInt32;
  QLen, Groups: Integer;
  MatchCount: GLuint;
begin
  ATotalMatches := 0;
  AGpuMS := 0.0;
  SetLength(Result, 0);
  if FLineCount <= 0 then
    Exit;
  wglMakeCurrent(FDC, FRC);
  SW := TStopwatch.StartNew;
  ZeroVal := 0;
  glBindBuffer(GL_ATOMIC_COUNTER_BUFFER, FAtomicBuf);
  glBufferSubData(GL_ATOMIC_COUNTER_BUFFER, 0, SizeOf(GLuint), @ZeroVal);
  glUseProgram(FProgram);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 0, FSSBOIn);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 1, FSSBOOut);
  glBindBufferBase(GL_ATOMIC_COUNTER_BUFFER, 2, FAtomicBuf);
  QLen := Min(48, Length(AQuery));
  PackUpper48(AQuery, QPacked);
  glUniform1ui(uCountLoc, UInt32(FLineCount));
  glUniform1ui(uMinLevelLoc, AMinLevel);
  glUniform1ui(uTimeFromLoc, ATimeFromSec);
  glUniform1ui(uTimeToLoc, ATimeToSec);
  glUniform1i(uQueryLenLoc, QLen);
  glUniform1uiv(uQueryLoc, 12, @QPacked[0]);
  Groups := (FLineCount + 255) div 256;
  glDispatchCompute(Groups, 1, 1);
  glMemoryBarrier(GL_SHADER_STORAGE_BARRIER_BIT or GL_ATOMIC_COUNTER_BARRIER_BIT);
  glBindBuffer(GL_ATOMIC_COUNTER_BUFFER, FAtomicBuf);
  glGetBufferSubData(GL_ATOMIC_COUNTER_BUFFER, 0, SizeOf(GLuint), @MatchCount);
  ATotalMatches := Integer(MatchCount);
  if ATotalMatches > 0 then
  begin
    SetLength(Result, ATotalMatches);
    glBindBuffer(GL_SHADER_STORAGE_BUFFER, FSSBOOut);
    glGetBufferSubData(GL_SHADER_STORAGE_BUFFER, 0, Int64(ATotalMatches) * SizeOf(UInt32), @Result[0]);
  end;
  glFinish;
  SW.Stop;
  AGpuMS := SW.Elapsed.TotalMilliseconds;
end;

function TLogGPUFilter.GetPreviewLine(ALineIndex0: Integer): string;
begin
  if (ALineIndex0 >= 0) and (ALineIndex0 < Length(FRawPreview)) then
    Result := FRawPreview[ALineIndex0]
  else
    Result := '';
end;

end.

