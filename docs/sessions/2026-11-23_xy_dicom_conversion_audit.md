# 湘雅 DICOM 全量转 NIfTI 与 BIDS 逻辑审计

在本地 Windows `D:\projects\efny-pipeline` 执行，开始时 Git 为 `7c471f6`，工作区干净。读取 `X:\xuhaoshu\code\XY_dcm2bids` 的现有转换脚本和历史场图 QC 表。输入清单由 `X:\湘雅核磁数据` 和 `X:\湘雅8月` 生成，选中 52 个采集记录。原始目录和既有 BIDS 作为只读来源。本次执行范围为 DICOM 转 NIfTI、逐序列审计与 BIDS 规则回放。

本机工具为 Python 3.12.9、pydicom 3.0.2、NiBabel 5.4.2，转换器为 `D:\software\MRIcroGL_windows\MRIcroGL\Resources\dcm2niix.exe`（v1.0.20220720）。`uv run --with pydicom` 使用临时依赖环境。无 Slurm 作业。明细、NIfTI、外部审计脚本和逐记录日志位于 `D:\XY_NIfTI_audit_20261123`。

先按两种目录布局及含多个 Study 的实际记录试转换。对 v1.0.20220720 显式传入 `-m 2` 的试验打印了忽略 Series UID 的提示，正式运行使用 `-m n` 并按 Series UID 记录转换结果。全量执行命令如下，`--record` 可以限制到指定采集目录名，输出有完整记录时复用。

```powershell
$xyAuditRoot = 'D:\XY_NIfTI_audit_20261123'
uv run --no-sync --python 3.12 --with pydicom python `
  "$xyAuditRoot\convert_xy.py" --workers 7 `
  --dir-variants "$xyAuditRoot\directory_variants.json"
```

后段试验并使用本地 SSD staging，增加 `--staging-root` 和 `--cache-archive`，同一记录的转换规则保持一致。每条记录的转换器实参和日志由 `logs/` 保存。核心实参为 `-g i -d 9 -a n -i n -b y -ba y -m n -z i -1 -w 2 -f series_%s_%j`，输入 staging 目录在转换后回收。

逻辑审计见 [湘雅 DICOM 转 NIfTI 与 BIDS 逻辑审计](../xy_dicom_conversion_audit.md)。

## 首批终态

2026-11-23 17:44（北京时间）前 52 个记录均完成处理。51 个记录有 198,012 个影像 SOP 实例和 1,249 个影像序列，转换后有 1,656 个 NIfTI 及对应 JSON。其中 50 个记录全部序列生成 NIfTI，编号 160 为部分转换，编号 103 无影像。编号 158 耗时偏长，最终退出码为 0，源实例数与输出日志一致。所有影像均使用 v1.0.20220720 转换。

同名覆盖问题用记录 172 的实际 DICOM 小样本复现，试验日志为 `name_collision_probe.log`。编号 160 的静息场图缺片，核对 `AcquisitionNumber` 和 64 个空间位置后单独恢复 3 个完整卷。源选择清单、影像和日志在 `recovered_complete_volumes/`。恢复结果与主批次计数独立，且两方向都记录为 `j-`。

汇总通过同目录的 `summarize_xy.py` 和 `qc_xy_converted.py` 生成。`summary_run.log` 与 `qc_run.log` 保存终态检查。全批有 23 个记录、52 个同协议重复采集组合，且存在跨 Study 的场图自动链接。BIDS 规则以清单回放；本批提交仅包含说明文档。后续原始数据正在拷贝，首批范围由逐记录完成清单固定。
