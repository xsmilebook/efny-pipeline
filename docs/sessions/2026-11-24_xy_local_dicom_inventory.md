# 湘雅本地原始 DICOM 序列覆盖与重扫核查

在本地 Windows 仓库 `D:\projects\efny-pipeline` 执行。开始时为 Git `8334465`，工作区干净。只读输入为 `E:\brain-project\neuro-data\xiangya\raw` 下 134 个目录，以及 `X:\xuhaoshu\code\XY_dcm2bids` 的现有 MATLAB 脚本。THU 使用仓库当前 `scripts/neuroimaging/dicom2bids_checked.m`、既有文件夹清单和会话记录作对照，本机未找到 THU 脚本配置的原始输入。无集群作业。

使用 Python 3.12.9、pydicom 3.0.2 和 `D:\software\MRIcroGL_windows\MRIcroGL\Resources\dcm2niix.exe`（v1.0.20220720）。用于本次核查的独立脚本及清单位于 `D:\XY_DICOM_inventory_20261124`，与前一日的共享目录审计分开保存。临时 pydicom 环境通过 `uv run --no-sync` 获取。按每个候选文件夹的文件名排序取样，在含序列名的文件夹均匀取 7 点，在其余文件夹均匀取 33 点，均补上首尾各三个文件，去除重复抽样位点。用 `pydicom.dcmread(..., stop_before_pixels=True)` 读头部，按 Study、Series 和 SOP UID 识别影像。完成 40,865 个候选文件头核查，18 个目录还逐文件读取，共 65,546 个唯一影像 SOP。与抽查对照时，这 18 个目录只额外发现了定位像的 Series UID。

```powershell
$xySource = 'E:\brain-project\neuro-data\xiangya\raw'
$xyAudit = 'D:\XY_DICOM_inventory_20261124'
uv run --no-sync --python 3.12 --with pydicom python `
  "$xyAudit\triage.py" $xySource "$xyAudit\triage-standard.jsonl" 6
uv run --no-sync --python 3.12 --with pydicom python `
  "$xyAudit\inventory.py" $xySource "$xyAudit\records.jsonl" 6 `
  104 105 106 107 108 110 111 113 114 115 116 117
uv run --no-sync --python 3.12 --with pydicom python `
  "$xyAudit\inventory.py" $xySource "$xyAudit\focused.jsonl" 6 148 174 183 202 160 224
.venv\Scripts\python.exe "$xyAudit\summarize.py" $xyAudit write
```

`repeat_candidates.json` 保存重复采集候选的日期、编号、Study 序号、采集时间及 Series UID。混装目录抽样得出的序列暂不估算实例数。`record_coverage.json` 保存目录级覆盖。134 个目录中有 44 个出现同类型不同采集时刻或 Study 的影像，其中至少 35 个有同 Study 内重扫。完整盘点确认本地 148、202 缺少三种任务 BOLD，174、183 缺少 switch，202 也缺少主 DWI 及反向 b=0。160 的无 `_TASK` 标记 PA 与 AP 各为 94、136 个实例，与前次缺片审计一致。

编号 296 的 SST 通过单个短路径 junction 只读暴露给 dcm2niix，参数为 `-g i -d 0 -a n -i n -b y -ba y -m n -z n -w 2 -f series_%s_%j`。转换器退出码为 0，NIfTI 头确认 335 卷和 TR 2 秒。该 NIfTI 与 junction 已移除，转换日志和 JSON 留在审计目录。全部 11 份 `SST_0702` CSV 另核对了所需字段、试次计数、触发零点及采集窗。未运行 MATLAB 批转换或完整 BIDS 验证，未给跨 Study 候选指定最终访视。

覆盖结果、与 THU 的差异及取舍依据见 [湘雅 DICOM 转 NIfTI 与 BIDS 逻辑审计](../xy_dicom_conversion_audit.md)。

## 人工复核工作簿

按用户要求，将旧审计目录中的主要结果整理至 `E:\brain-project\neuro-data\xiangya\湘雅_DICOM审计_2026-11-24.xlsx`。工作簿提供 134 行采集覆盖表、85 个重扫组合及其 220 条候选序列明细。重扫复核表预留保留候选号和复核备注，候选明细保留 Series UID、采集时间及计数依据。保存后与源清单逐行核对，并验证了筛选和冻结表头。原审计目录 `D:\XY_DICOM_inventory_20261124` 已移入回收站，上述命令保留为原审计的执行记录。


## 基于 THU 的转换设计

用户确认重复影像与任务 CSV 各自优先选择数据最完整者，数量相同时选最新。任务 BOLD 不设额外协议卷数门槛，扩散处理沿用 THU。以 DICOM Study 保留来源，允许同一原始目录内各 Study 的同类序列共同参与重扫筛选。160 号的“缺片”是体积缺少二维层面，历史恢复是提取完整三维体积。逐步逻辑、定向验收和待定情形见 [湘雅 DICOM 转 BIDS 方案](../../PLAN.md#2026-11-24-湘雅-dicom-转-bids-方案)。本次只确定方案。

### 目录更名及规则确认

复核本地 134 个采集目录，现均符合常规命名。173 按普通记录处理，195 和 197 的不同日期各自独立。静息优先 180 帧，逐项报告超过 180 帧的候选。跨 Study 的等量候选可利用 Study 目录中的检查日期时间决胜。功能场图同极性时沿用 THU 警告并保留关联，缺少合格场图时继续处理 BOLD 和其他可用数据。THU 的 T1w 取 Prescan Normalize 重建。BOLD 与 CSV 继续独立取最全、并列最新。此次仅更新方案，前述原目录名和工作簿为更名前的审计快照。

### XY 入口实现与定向验证

新增 MATLAB 入口 `dicom2bids_XY` 和 Python DICOM 头部索引，使用项目 `.venv` 的 pydicom。影像命名、事件转换和场图元数据与 THU 共用实现。按用户确认，T1w 优先 NORM，缺少时选原始 MPRAGE。目录名示例为 `sub-XY202508160283`。既有审计支持 134/134 个采集记录各至少有一对同次普通与 NORM 重建。

本机 MATLAB R2025a、dcm2niix v1.0.20220720、pydicom 3.0.2。工作区基线为 `3a8b645` 加本次实现。对 E 盘原始 283 号在仓库临时目录执行单记录转换，核对选择表、NIfTI 维度、同 Study 前置场图双向关联和梯度文件。三段静息各 180 帧，SST、switch、nback 分别为 335、209、219 帧。nback CSV 缺少反应时列，遵从 THU 字段规则，写出影像并报告事件失败。160 号做头部检查。对 283 号原始 T1 与三帧静息组成的小样本，分别验证无 NORM 回退、去重及缺少场图。未生成全批正式 BIDS。

合成回归命令为 `uv run --locked python tests/test_xy_dicom2bids.py "D:\software\MRIcroGL_windows\MRIcroGL\Resources\dcm2niix.exe"`，调用真实 MATLAB 和 dcm2niix，覆盖二维切片组成的 BOLD、180/181 帧选择、最长后取最新、两个日期的同编号记录及两类 T1 选择。

### 反应时缺列与全批事件生成

在工作区基线 5b4be25 上修改 XY 的事件规则。被试反应时整列缺失时逐试次写入 n/a，保留扫描触发零点、事件持续时间、试次条件和原始正确性。THU 使用原有必需字段。用 MATLAB R2025a 对本地原始目录中的 134 条记录、每条三项任务，在临时目录按改前和改后规则分别选择 CSV 并写出 TSV。共 394 个有对应任务 BOLD 的组合。初版仅 283 号 nback 失败；新规则全部写出，原已成功的 393 份内容一致。283 号有 120 条事件、14 条持续时间缺失。另在合成回归中覆盖了缺少被试反应时仍能按原触发计算事件的情形。临时结果未发布到正式 BIDS。

### 多记录并行转换

工作区基线为 986ac0b。参照 THU 的 4 worker 记录级并行，将 XY 的多记录入口改用 parfor。单记录直接执行，多记录默认最多并行 4 条，可通过第六个参数调整上限；已有进程池较小时沿用实际可用进程数。每条记录独立写出，批次结束后按输入顺序汇总失败信息。

在本机使用 MATLAB R2025a 和既有 dcm2niix，运行上一节相同的合成回归命令。进程池实际连接 4 个 worker，4 个合成记录均生成各自的 BIDS 影像和来源表，共享的 dataset_description.json 可读取。测试临时目录已自动清理。正式 134 条记录尚未启动，未实测全批并行耗时。
