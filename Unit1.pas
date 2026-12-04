unit Unit1;

interface

uses
  System.SysUtils, System.Classes, System.Diagnostics, System.Math,
  System.Generics.Collections,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Dialogs,
  FMX.Controls.Presentation, FMX.StdCtrls, FMX.Edit, FMX.Memo, FMX.ScrollBox,
  FMX.Layouts,
  uGPUStringList;

type
  TForm1 = class(TForm)
    procedure FormCreate(Sender: TObject);
  private
    FEditSearch: TEdit;
    FChkCase: TCheckBox;
    FBtnIndex: TButton;
    FBtnFindAll: TButton;
    FMemo: TMemo;
    FLblInfo: TLabel;
    FList: TGPUStringList;
    FBaseList: TStringList;
    procedure BuildUI;
    procedure PopulateLists;
    procedure BtnIndexClick(Sender: TObject);
    procedure BtnFindAllClick(Sender: TObject);
    procedure LogLine(const S: string);
  end;

var
  Form1: TForm1;

implementation

{$R *.fmx}

procedure TForm1.FormCreate(Sender: TObject);
begin
  BuildUI;
  PopulateLists;
  LogLine('Ready. GPU threshold = ' + IntToStr(FList.GPUThreshold));
  LogLine('GPU mode: Lazy (auto-init on first query >= ' + IntToStr(FList.GPUThreshold) + ')');
end;

procedure TForm1.BuildUI;
var
  TopBar: TLayout;
begin
  Caption := 'GPU StringList Benchmark (1,000,000 items)';

  FLblInfo := TLabel.Create(Self);
  FLblInfo.Parent := Self;
  FLblInfo.Position.X := 12;
  FLblInfo.Position.Y := 10;
  FLblInfo.Width := 940;
  FLblInfo.AutoSize := True;
  FLblInfo.Text := 'Type a substring, then click a benchmark button.';

  TopBar := TLayout.Create(Self);
  TopBar.Parent := Self;
  TopBar.Align := TAlignLayout.Top;
  TopBar.Height := 44;
  TopBar.Position.Y := 30;

  FEditSearch := TEdit.Create(Self);
  FEditSearch.Parent := TopBar;
  FEditSearch.Position.X := 12;
  FEditSearch.Position.Y := 6;
  FEditSearch.Width := 300;
  FEditSearch.Text :=
    'Kunde #500000 – Müller & Söhne – Artikel SKU-500000 (199,99 €)';

  FChkCase := TCheckBox.Create(Self);
  FChkCase.Parent := TopBar;
  FChkCase.Position.X := 322;
  FChkCase.Position.Y := 10;
  FChkCase.Width := 130;
  FChkCase.Text := 'Case Sensitive';
  FChkCase.IsChecked := False;

  FBtnIndex := TButton.Create(Self);
  FBtnIndex.Parent := TopBar;
  FBtnIndex.Position.X := 460;
  FBtnIndex.Position.Y := 4;
  FBtnIndex.Width := 200;
  FBtnIndex.Height := 32;
  FBtnIndex.Text := 'Benchmark IndexOf';
  FBtnIndex.OnClick := BtnIndexClick;

  FBtnFindAll := TButton.Create(Self);
  FBtnFindAll.Parent := TopBar;
  FBtnFindAll.Position.X := 670;
  FBtnFindAll.Position.Y := 4;
  FBtnFindAll.Width := 260;
  FBtnFindAll.Height := 32;
  FBtnFindAll.Text := 'Benchmark FindAll Substring';
  FBtnFindAll.OnClick := BtnFindAllClick;

  FMemo := TMemo.Create(Self);
  FMemo.Parent := Self;
  FMemo.Align := TAlignLayout.Client;
  FMemo.Margins.Top := 4;
end;

procedure TForm1.PopulateLists;
var
  I: Integer;
  S: string;
begin
  FList := TGPUStringList.Create;
  FList.GPUThreshold := 4096;
  FBaseList := TStringList.Create;

  for I := 0 to 999999 do
  begin
    S := Format('Kunde #%d – Müller & Söhne – Artikel SKU-%6d (199,99 €)',
      [I, I]);
    FList.Add(S);
    FBaseList.Add(S);
  end;
end;

procedure TForm1.LogLine(const S: string);
begin
  FMemo.Lines.Add(S);
end;

procedure TForm1.BtnIndexClick(Sender: TObject);
var
  S: string;
  T0: TStopwatch;
  CpuResult, GpuColdResult, GpuWarmResult: Integer;
  CpuMs, GpuColdMs, GpuWarmMs: Double;
begin
  S := FEditSearch.Text;
  if S = '' then Exit;

  // CPU baseline
  T0 := TStopwatch.StartNew;
  CpuResult := FBaseList.IndexOf(S);
  CpuMs := T0.Elapsed.TotalMilliseconds;

  FList.CaseSensitive := FChkCase.IsChecked;

  // GPU 1st call (may include auto-sync upload)
  T0 := TStopwatch.StartNew;
  GpuColdResult := FList.IndexOf(S);
  GpuColdMs := T0.Elapsed.TotalMilliseconds;

  // GPU 2nd call (warm VRAM, no upload)
  T0 := TStopwatch.StartNew;
  GpuWarmResult := FList.IndexOf(S);
  GpuWarmMs := T0.Elapsed.TotalMilliseconds;

  LogLine('--- IndexOf("' + S + '") ---');
  LogLine(Format('CPU TStringList      : %d in %.2f ms', [CpuResult, CpuMs]));
  LogLine(Format('GPU 1st (cold+upload): %d in %.2f ms (upload %.2f ms)',
    [GpuColdResult, GpuColdMs, FList.LastUploadTimeMs]));
  LogLine(Format('GPU 2nd (warm VRAM)  : %d in %.2f ms',
    [GpuWarmResult, GpuWarmMs]));
  if GpuWarmMs > 0 then
    LogLine(Format('Speedup (warm): %.2fx', [CpuMs / GpuWarmMs]));

  if (CpuResult <> GpuColdResult) or (CpuResult <> GpuWarmResult) then
    LogLine('!!! MISMATCH: CPU=' + IntToStr(CpuResult) +
      ' GPUcold=' + IntToStr(GpuColdResult) +
      ' GPUwarm=' + IntToStr(GpuWarmResult))
  else
    LogLine('Results match OK');
  LogLine('');
end;

procedure TForm1.BtnFindAllClick(Sender: TObject);
var
  S: string;
  T0: TStopwatch;
  CpuHits, GpuHits: TArray<Integer>;
  I: Integer;
  CpuMs, GpuColdMs, GpuWarmMs: Double;
  Match: Boolean;
  CpuSet: TDictionary<Integer, Byte>;
begin
  S := FEditSearch.Text;
  if S = '' then Exit;

  T0 := TStopwatch.StartNew;
  SetLength(CpuHits, 0);
  for I := 0 to FBaseList.Count - 1 do
  begin
    if FChkCase.IsChecked then
    begin
      if Pos(S, FBaseList[I]) > 0 then
      begin
        SetLength(CpuHits, Length(CpuHits) + 1);
        CpuHits[High(CpuHits)] := I;
      end;
    end
    else
    begin
      // AnsiUpperCase folds umlauts (a-umlaut -> A-umlaut, ...) the same
      // way the GPU path does, so CPU and GPU results stay comparable.
      if Pos(AnsiUpperCase(S), AnsiUpperCase(FBaseList[I])) > 0 then
      begin
        SetLength(CpuHits, Length(CpuHits) + 1);
        CpuHits[High(CpuHits)] := I;
      end;
    end;
  end;
  CpuMs := T0.Elapsed.TotalMilliseconds;

  // 1st call (triggers automatic Attach-on-Command upload if dirty)
  T0 := TStopwatch.StartNew;
  GpuHits := FList.FindAll(S, FChkCase.IsChecked, 50000);
  GpuColdMs := T0.Elapsed.TotalMilliseconds;

  // 2nd call (warm VRAM query, zero upload)
  T0 := TStopwatch.StartNew;
  GpuHits := FList.FindAll(S, FChkCase.IsChecked, 50000);
  GpuWarmMs := T0.Elapsed.TotalMilliseconds;

  LogLine('--- FindAll("' + S + '") ---');
  LogLine(Format('CPU hits            : %d in %.2f ms', [Length(CpuHits), CpuMs]));
  LogLine(Format('GPU 1st (cold+upload): %d in %.2f ms (upload %.2f ms)',
    [Length(GpuHits), GpuColdMs, FList.LastUploadTimeMs]));
  LogLine(Format('GPU 2nd (warm VRAM)  : %d in %.2f ms',
    [Length(GpuHits), GpuWarmMs]));
  if GpuWarmMs > 0 then
    LogLine(Format('Speedup (warm)       : %.2fx', [CpuMs / GpuWarmMs]));
  LogLine('ContainsSubStr: ' + BoolToStr(FList.ContainsSubStr(S, FChkCase.IsChecked), True));

  LogLine('First 10 GPU matches:');
  for I := 0 to Min(9, Length(GpuHits) - 1) do
    LogLine(Format('  [%d] %s', [GpuHits[I], FList[GpuHits[I]]]));

  Match := Length(CpuHits) = Length(GpuHits);
  if Match then
  begin
    CpuSet := TDictionary<Integer, Byte>.Create;
    try
      for I := 0 to Length(CpuHits) - 1 do
        CpuSet.AddOrSetValue(CpuHits[I], 1);
      for I := 0 to Length(GpuHits) - 1 do
        if not CpuSet.ContainsKey(GpuHits[I]) then
        begin
          Match := False;
          Break;
        end;
    finally
      CpuSet.Free;
    end;
  end;
  if Match then
    LogLine('Results match OK')
  else
    LogLine('!!! MISMATCH');
  LogLine('');
end;


end.
