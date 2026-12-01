unit Unit1;

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Variants, System.Classes,
  System.Diagnostics, System.Math, System.StrUtils, Vcl.Graphics, Vcl.Controls,
  Vcl.Forms, Vcl.Dialogs, Vcl.StdCtrls, Vcl.ExtCtrls,
  uGPULogFilter;

type
  TForm1 = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
  private
    PanelTop: TPanel;
    btnGen2M: TButton;
    btnLoadFile: TButton;
    btnBench: TButton;
    edtSearch: TEdit;
    cmbLevel: TComboBox;
    chkUseGPU: TCheckBox;
    lblStats: TLabel;
    MemoPreview: TMemo;
    OpenDialog1: TOpenDialog;

    FGPUFilter: TLogGPUFilter;
    FSimBytes: Int64;

    procedure BuildUI;
    procedure btnGen2MClick(Sender: TObject);
    procedure btnLoadFileClick(Sender: TObject);
    procedure btnBenchClick(Sender: TObject);
    procedure edtSearchChange(Sender: TObject);
    procedure cmbLevelChange(Sender: TObject);
    procedure chkUseGPUClick(Sender: TObject);
    function RunCpuBaseline(const AQuery: string; ALevelIdx: Integer;
      out ATotalMatches: Integer; out AElapsedMS: Double): TArray<UInt32>;
    procedure RunSearch;
  public
  end;

var
  Form1: TForm1;

implementation

{$R *.dfm}

procedure TForm1.BuildUI;
begin
  Caption := 'GPGPU-LogFileSearch — OpenGL 4.3 Compute Shader Log Scanner';
  Width := 1180;
  Height := 720;
  Position := poScreenCenter;
  Font.Name := 'Segoe UI';
  Font.Size := 9;

  OpenDialog1 := TOpenDialog.Create(Self);
  OpenDialog1.Filter := 'Log & Text Files (*.log;*.txt)|*.log;*.txt|All Files (*.*)|*.*';

  PanelTop := TPanel.Create(Self);
  PanelTop.Parent := Self;
  PanelTop.Align := alTop;
  PanelTop.Height := 76;
  PanelTop.BevelOuter := bvNone;

  btnGen2M := TButton.Create(Self);
  btnGen2M.Parent := PanelTop;
  btnGen2M.SetBounds(12, 10, 150, 28);
  btnGen2M.Caption := 'Generate 2M Lines';
  btnGen2M.OnClick := btnGen2MClick;

  btnLoadFile := TButton.Create(Self);
  btnLoadFile.Parent := PanelTop;
  btnLoadFile.SetBounds(168, 10, 120, 28);
  btnLoadFile.Caption := 'Load .log/.txt...';
  btnLoadFile.OnClick := btnLoadFileClick;

  btnBench := TButton.Create(Self);
  btnBench.Parent := PanelTop;
  btnBench.SetBounds(294, 10, 145, 28);
  btnBench.Caption := 'Benchmark GPU vs CPU';
  btnBench.OnClick := btnBenchClick;

  edtSearch := TEdit.Create(Self);
  edtSearch.Parent := PanelTop;
  edtSearch.SetBounds(448, 12, 310, 25);
  edtSearch.Anchors := [akLeft, akTop, akRight];
  edtSearch.TextHint := 'Search substring (e.g. timeout, 192.168, shard_03)...';
  edtSearch.OnChange := edtSearchChange;

  cmbLevel := TComboBox.Create(Self);
  cmbLevel.Parent := PanelTop;
  cmbLevel.SetBounds(766, 12, 125, 25);
  cmbLevel.Anchors := [akTop, akRight];
  cmbLevel.Style := csDropDownList;
  cmbLevel.Items.Add('ALL Levels');
  cmbLevel.Items.Add('INFO+');
  cmbLevel.Items.Add('WARN+');
  cmbLevel.Items.Add('ERROR+');
  cmbLevel.Items.Add('FATAL only');
  cmbLevel.ItemIndex := 0;
  cmbLevel.OnChange := cmbLevelChange;

  chkUseGPU := TCheckBox.Create(Self);
  chkUseGPU.Parent := PanelTop;
  chkUseGPU.SetBounds(900, 15, 265, 20);
  chkUseGPU.Anchors := [akTop, akRight];
  chkUseGPU.Caption := 'Use OpenGL 4.3 Compute Shader (GPU)';
  chkUseGPU.Font.Style := [fsBold];
  chkUseGPU.Checked := True;
  chkUseGPU.OnClick := chkUseGPUClick;

  lblStats := TLabel.Create(Self);
  lblStats.Parent := PanelTop;
  lblStats.SetBounds(14, 48, 1150, 20);
  lblStats.Anchors := [akLeft, akTop, akRight];
  lblStats.Font.Style := [fsBold];
  lblStats.Caption := 'Initializing OpenGL 4.3 Compute context...';

  MemoPreview := TMemo.Create(Self);
  MemoPreview.Parent := Self;
  MemoPreview.Align := alClient;
  MemoPreview.Font.Name := 'Consolas';
  MemoPreview.Font.Size := 9;
  MemoPreview.ReadOnly := True;
  MemoPreview.ScrollBars := ssBoth;
  MemoPreview.WordWrap := False;
end;

procedure TForm1.FormCreate(Sender: TObject);
begin
  BuildUI;
  FGPUFilter := TLogGPUFilter.Create(3000000);
  btnGen2MClick(nil);
end;

procedure TForm1.FormDestroy(Sender: TObject);
begin
  FGPUFilter.Free;
end;

procedure TForm1.btnGen2MClick(Sender: TObject);
var
  GenMS: Double;
  Count: Integer;
begin
  Screen.Cursor := crHourGlass;
  try
    Count := FGPUFilter.GenerateSyntheticLogs(2000000, GenMS, FSimBytes);
    lblStats.Caption := Format('Loaded %d synthetic log lines (%.1f MB) into VRAM in %.1f ms',
      [Count, FSimBytes / (1024 * 1024), GenMS]);
  finally
    Screen.Cursor := crDefault;
  end;
  RunSearch;
end;

procedure TForm1.btnLoadFileClick(Sender: TObject);
var
  LoadMS: Double;
  Count: Integer;
begin
  if not OpenDialog1.Execute then Exit;
  Screen.Cursor := crHourGlass;
  try
    Count := FGPUFilter.LoadFromFile(OpenDialog1.FileName, LoadMS, FSimBytes);
    lblStats.Caption := Format('Loaded %d lines (%.1f MB) from file into VRAM in %.1f ms',
      [Count, FSimBytes / (1024 * 1024), LoadMS]);
  finally
    Screen.Cursor := crDefault;
  end;
  RunSearch;
end;

function TForm1.RunCpuBaseline(const AQuery: string; ALevelIdx: Integer;
  out ATotalMatches: Integer; out AElapsedMS: Double): TArray<UInt32>;
var
  SW: TStopwatch;
  I: Integer;
  Line: string;
begin
  SW := TStopwatch.StartNew;
  ATotalMatches := 0;
  SetLength(Result, 200);
  for I := 0 to FGPUFilter.LineCount - 1 do
  begin
    Line := FGPUFilter.GetPreviewLine(I);
    if ALevelIdx > 0 then
    begin
      if (ALevelIdx = 4) and (Pos('[FATAL]', Line) = 0) then Continue;
      if (ALevelIdx = 3) and (Pos('[ERROR]', Line) = 0) and (Pos('[FATAL]', Line) = 0) then Continue;
      if (ALevelIdx = 2) and (Pos('[WARN', Line) = 0) and (Pos('[ERROR]', Line) = 0) and (Pos('[FATAL]', Line) = 0) then Continue;
    end;
    if (AQuery = '') or ContainsText(Line, AQuery) then
    begin
      if ATotalMatches < Length(Result) then
        Result[ATotalMatches] := UInt32(I);
      Inc(ATotalMatches);
    end;
  end;
  SW.Stop;
  AElapsedMS := SW.Elapsed.TotalMilliseconds;
end;

procedure TForm1.btnBenchClick(Sender: TObject);
var
  Query: string;
  GpuHits, CpuHits: TArray<UInt32>;
  GpuMatches, CpuMatches: Integer;
  GpuMS, CpuMS, Speedup: Double;
begin
  if (FGPUFilter = nil) or (FGPUFilter.LineCount = 0) then Exit;
  Query := Trim(edtSearch.Text);
  if Query = '' then
  begin
    Query := 'timeout';
    edtSearch.Text := Query;
  end;

  lblStats.Caption := Format('Running GPU vs CPU benchmark on %d lines (%.1f MB) for "%s"...',
    [FGPUFilter.LineCount, FSimBytes / (1024 * 1024), Query]);
  lblStats.Repaint;
  Screen.Cursor := crHourGlass;
  try
    GpuHits := FGPUFilter.Filter(Query, UInt32(cmbLevel.ItemIndex), 0, 86399, GpuMatches, GpuMS);
    CpuHits := RunCpuBaseline(Query, cmbLevel.ItemIndex, CpuMatches, CpuMS);
  finally
    Screen.Cursor := crDefault;
  end;

  if GpuMS > 0.001 then
    Speedup := CpuMS / GpuMS
  else
    Speedup := 0;

  lblStats.Caption := Format('BENCHMARK (%d lines, %.1f MB, query="%s"): GPU = %.2f ms (%d hits) | CPU = %.2f ms (%d hits) -> %.0fx faster!',
    [FGPUFilter.LineCount, FSimBytes / (1024 * 1024), Query, GpuMS, GpuMatches, CpuMS, CpuMatches, Speedup]);
end;

procedure TForm1.edtSearchChange(Sender: TObject);
begin
  RunSearch;
end;

procedure TForm1.cmbLevelChange(Sender: TObject);
begin
  RunSearch;
end;

procedure TForm1.chkUseGPUClick(Sender: TObject);
begin
  if not chkUseGPU.Checked then
  begin
    lblStats.Caption := 'CPU mode selected — type a search query or click "Benchmark GPU vs CPU" to compare.';
    Exit;
  end;
  RunSearch;
end;

procedure TForm1.RunSearch;
var
  Hits: TArray<UInt32>;
  TotalMatches, I, ShowCount: Integer;
  ElapsedMS: Double;
  SB: TStringBuilder;
begin
  if (FGPUFilter = nil) or (FGPUFilter.LineCount = 0) then Exit;

  if chkUseGPU.Checked then
  begin
    Hits := FGPUFilter.Filter(edtSearch.Text, UInt32(cmbLevel.ItemIndex),
      0, 86399, TotalMatches, ElapsedMS);
  end
  else
  begin
    Screen.Cursor := crHourGlass;
    try
      Hits := RunCpuBaseline(edtSearch.Text, cmbLevel.ItemIndex, TotalMatches, ElapsedMS);
    finally
      Screen.Cursor := crDefault;
    end;
  end;

  lblStats.Caption := Format('[%s] Scanned %d lines (%.1f MB) -> %d matches in %.2f ms',
    [IfThen(chkUseGPU.Checked, 'GPU Compute', 'CPU Loop'),
     FGPUFilter.LineCount, FSimBytes / (1024 * 1024), TotalMatches, ElapsedMS]);

  SB := TStringBuilder.Create;
  try
    ShowCount := Min(150, TotalMatches);
    for I := 0 to ShowCount - 1 do
      SB.AppendLine(FGPUFilter.GetPreviewLine(Integer(Hits[I])));
    if TotalMatches > ShowCount then
      SB.AppendLine(Format('... (%d more matches omitted in preview)', [TotalMatches - ShowCount]));
    MemoPreview.Lines.Text := SB.ToString;
  finally
    SB.Free;
  end;
end;

end.

