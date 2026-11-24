# 湘雅 DICOM 转 NIfTI 与 BIDS 逻辑审计

## 仓库中的 XY 转换入口（2026-11-24）

在 MATLAB 中调用 `dicom2bids_XY(records, rawFolder, workFolder, bidsFolder, dcm2niix)`。只传采集目录名时使用 README 中的本机默认路径。每个原始目录对应一个日期与编号共同标识的 BIDS 记录。例如 `XY_20250816_283_THY` 转为 `sub-XY202508160283`。195 和 197 按各自的日期分开。此前审计中的旧脚本、历史命名和建议保留为审计快照。

| 环节 | 当前实现 |
| --- | --- |
| 识别序列 | 递归查找 MRI 容器，按 Series UID 集合影像并保留 Study UID，按 SOP UID 去重。优先读取 SeriesDescription，缺少时取 ProtocolName。转换时为每个 UID 单独暂存输入，以免混装或重用序号导致覆盖。 |
| T1w | 在同一记录的全部 Study 中，优先选有 NORM 标记或西门子私有头明确记录 Prescan 归一化的 MPRAGE。缺少时选 ImageType 标记 ORIGINAL 的原始 MPRAGE。同类候选先取唯一实例数最多者，再取采集时间最新者。既有审计在 134/134 个记录中至少发现一对同次普通与 NORM T1，共 158 对。 |
| T2w 与 BOLD | T2w 先比同编码实例数，再比时间。静息各 run 优先选 180 帧；缺少 180 帧时取最长，再取最新。逐个报告超过 180 帧的候选和选中状态。任务按实际体积数、采集时间选择，无额外协议长度门槛。BOLD 各候选先按 UID 转换，再读 NIfTI 帧数。跨 Study 时间并列时使用检查时间，序号仅在同 Study 内决胜。 |
| 功能场图 | 在同 Study 内以最大实例数筛选，在普通组和任务组内分别配平 AP/PA。每段 BOLD 取两侧均在它之前、结束序号最近的唯一配对。二维层面重复次数不一致、方向缺失、几何或共有时间参数不匹配、转换失败等情况会排除相应配对。无可用配对时保留 BOLD 并省略 B0FieldSource。按 THU 约定，同极性警告后仍保留其他检查通过的配对。 |
| DWI 与事件 | 主 DWI 与反向 b=0 必须来自同一 Study，两者都缺失时跳过扩散，单侧缺失时报告该记录失败。任务 CSV 独立按数据行数和文件名时间选择，复用 THU 事件字段与触发零点。CSV 缺失或解析失败时保留影像并报告。 |
| 写出与复核 | 影像和事件位于 BIDS 根目录的 `sub-XY…` 下。私有工作目录的同名子目录中，`series.tsv` 记录候选来源、UID、归一化标记、数量、选中状态、超长静息及目标文件；`events_sources.tsv` 记录任务来源、写出状态和失败原因。中间 DICOM/NIfTI 副本随本次转换结束清理。批次中个别记录失败时继续处理其余记录，结束时汇总失败。 |

定向验证使用临时输出。283 号两个 Study 共四条 T1 候选，最终选中较晚 Study 的 NORM。14 个影像及其 JSON 成对，六段 BOLD 均关联了同 Study 的前置场图，DWI 梯度文件存在。初版验证写出 SST 和 switch 事件及 219 帧 nback 影像。nback CSV 缺少 `key_resp.rt`，经下述修正后亦可生成事件表。用其原始 T1 和三帧静息数据另测，验证了无 NORM 回退、实例去重、跨目录归组及缺少场图时保留 BOLD。160 号原始头复核检出静息 PA/AP 分别有 94/136 张且层面重复次数不一致，任务场图两个方向各 192 张。合成回归用例验证 180 与 181 帧并存时的选择、超长报告、缺少 180 时的排序和同编号跨日期命名。以上为代码和定向样本验收，134 个记录的正式 BIDS 尚未批量生成。

批量入口 `dicom2bids_XY("all")` 参照 THU，在独立 MATLAB 工作进程中同时处理最多 4 个采集记录。每个记录内部仍依次处理影像序列。并行上限可用第六个参数设置；值为 1 时串行。单记录调用直接在当前 MATLAB 进程执行。

### 任务事件全批复核

用 MATLAB 对 134 个记录的 SST、nback、switch 分别回放修正前后的 CSV 选择、事件计算和 TSV 写出。按原始影像审计应有 394 个记录与任务组合。初版生成 393 份，唯一有源 CSV 而写出失败的是 283 号 nback。其 120 个试次的按键均记为 `None`，CSV 没有被试反应时列。XY 现在将缺失的反应时写作 `n/a`，继续按扫描触发时间、试次时间和条件标签生成事件。行为来源表的 `responseTimeColumnMissing` 标明整列缺失。扫描触发的 `MRI_Signal_s.rt` 仍参与 onset 计算。

修正后 SST 132/132、nback 132/132、switch 130/130 均生成非空事件表。283 号 nback 的 0-back、2-back 各 60 条，全部 onset 有限、反应时均为 `n/a`，其中 14 条因缺少停止时间，duration 也为 `n/a`。其余 393 个输出与原规则逐份比对一致。148 和 202 各缺三项任务，174 和 183 各缺 switch，共 8 个组合在既有影像审计中未检出相应 BOLD，此次也未检出相应 CSV。本次在临时目录验证事件写出，未运行全批影像转换。

## 2026-11-24 本地原始目录复核

输入为 `E:\brain-project\neuro-data\xiangya\raw` 下的 134 个采集目录，目录标签日期为 2024-01-24 至 2025-08-28。统计单位为采集目录。编号 195 和 197 分别出现在两个和三个不同日期的目录，需用访视表确认被试和访视映射。当前湘雅脚本将日期写入 `sub-`，因此会将这些日期作为不同的被试标签。

### 实际序列覆盖

本次在所有采集目录按文件夹抽查 40,865 个 DICOM 候选文件的头部，用 Study、Series 和 SOP UID 识别来源，另对 18 个目录逐文件核查，共 65,546 个唯一影像 SOP。下表中任务或扩散缺失的四个目录均已逐文件复核。观察到的重扫和同名冲突均为下限。未对完整本地批次重新转换 NIfTI 或检查所有影像的空间几何。

| 目标影像 | 检出的采集目录数 | 备注 |
| --- | ---: | --- |
| T1w、T2w、rest1、rest2、rest3 | 各 134 | T1 的普通与 `NORM` 重建在同一采集时刻可同时存在。 |
| SST、nback | 各 132 | 编号 148、202 未检出这两项。 |
| switch | 130 | 编号 148、174、183、202 未检出。 |
| 无 `_TASK` 标记的功能 AP/PA | 两个方向各 134 | 序列标签指示名义方向。 |
| 带 `_TASK` 标记的功能 AP/PA | 两个方向各 108 | 其余 26 个目录未检出单独标记的任务场图。编号 296 等只有一对功能场图，需核对该对的采集意图及与任务 BOLD 的兼容性。 |
| 主 DWI、反向 b=0 | 各 133 | 编号 202 未检出。 |

湘雅旧的两段式脚本能识别已检出的主要研究协议。实际转换存在三处覆盖缺口。

- `run_dicom2bids_XY.m` 仍调用 EFI 函数，`dicom2bids_XY.m` 的函数声明和目录正则也属于 EFI。可对照的两份湘雅批转换脚本分别识别 130 个常规目录和 3 个编号在缩写之前的目录。两者均漏掉附加编号位于缩写之后的 173 号目录，`findPsychFolder` 同样漏掉这一名称。111 个目录的影像文件夹没有明显的序列名，另有 23 个目录出现数字前缀的序列目录，如 `18_sms4_bold_sst`。全批实际影像文件夹均未命中 THU 的序列目录前缀规则。
- 至少 64 个目录、457 个「采集目录 × SeriesNumber」组合有不同影像 Series UID 共用序号，至少 112 个目录存在单一叶目录承载多个 Series UID。旧转换的 `series_%s` 配合 `-w 1` 会发生同名覆盖，上一轮已用真实 DICOM 复现。逐 Series UID 追踪输出并按实例对账，才能识别源缺失与转换丢失。[dcm2niix 参数](https://github.com/rordenlab/dcm2niix/blob/master/docs/source/dcm2niix.rst)
- 已查到两个 SST 版本，共用 `sms4_bold_sst` 影像标签。旧版完整 PsychoPy 有 120 条有效事件，2025 年 8 月有 11 个目录对应 `SST_0702`，每份有 180 条事件，所在序列目录各有 335 个 mosaic 文件。编号 296 实际转换得到 `104 × 104 × 64 × 335`，TR 为 2 秒。11 份长版 CSV 均满足旧脚本的字段与任务名规则，最后一次有结束时间的事件在触发后约 652 秒，落在 670 秒采集窗内。此项检查说明新版具备旧规则所需的字段和时间范围，实际触发和影像仍须按同次扫描核对。现有最长规则也会保留没有完整候选的短采集，例如本地编号 116 和 174 的 SST 分别为 160 和 153 卷。

### 重扫候选与取舍

134 个目录中观察到 69 个含 1 个影像 Study，57 个含 2 个，8 个含 3 个。至少 44 个目录发现同类序列有不同采集时间或 Study，共 85 个「采集目录 × 序列类型」组合。52 个组合在同一 Study 内存在两个不同采集时间，涉及至少 35 个目录。另有 33 个组合仅在不同 Study 间重复，涉及 19 个目录。这两类目录可以重叠。跨 Study 组合需结合扫描段和访视记录确定能否合并。按类别计数如下，方向分别计入场图组合。

| 类型 | 发现候选的采集目录 | 组合 | 同 Study 内有重扫的组合 |
| --- | ---: | ---: | ---: |
| BOLD | 27 | 34 | 23 |
| T1 / T2 | 31 | 36 | 20 |
| 功能场图 | 4 | 9 | 7 |
| 主 DWI / 反向 b=0 | 3 | 6 | 2 |

所有 134 个目录都能观察到至少一组同 Study、同采集时刻的普通和 `NORM` T1，共 158 组。该类同次重建未计入重扫。编号 115 的 nback 有 19、219 卷两个版本，编号 113 有两个 219 卷 nback 且有两份完整 CSV。编号 224 有一份完整和一份提前停止的 SST CSV，逐文件盘点仅见一段 161 卷的 SST。编号 265 的 switch 目录有 28、209 个 mosaic 文件。编号 172 的两个 rest1 和两个 rest2 分属不同 Study，上一轮转换确认它们均为 180 卷。

建议对经确认属于同次访视、同一协议版本的重扫，只保留一条通过完整性及影像 QC 的分析序列。任务 BOLD 先按协议卷数和同次触发／行为日志确认配对，等长完整候选仍需看图像质量和采集记录。静息态按 rest1、rest2、rest3 分别取舍。T1 先按采集归组，再选择合格的 `NORM` 重建。功能 AP/PA 和主 DWI／反向 b=0 按配对整体选择，核对同次扫描段、实际 PE 极性、读出参数及几何。正式 BIDS 应给已确认的不同访视保留 `ses-`，并用源 Series UID 记录每条纳入和排除理由。[BIDS MRI 规范](https://bids-specification.readthedocs.io/en/stable/modality-specific-files/magnetic-resonance-imaging-data.html)

### 与当前 THU 入口的差异

| 环节 | THU `dicom2bids_checked.m` | 湘雅 `nifti2bids_XY.m` |
| --- | --- | --- |
| 来源发现与重扫选择 | 在 `MRIdata` 中按命名规则找序列目录，再按 DICOM 文件数、日期与时间筛选，最后转选中的序列。静息优先 180，缺少 180 时取最新。 | 先递归转 NIfTI，再据 JSON 协议名和 NIfTI 卷数筛选。静息缺少 180 时取最长、并列取时间值最大者。湘雅的目录布局要求按 DICOM UID 保留来源和采集顺序。 |
| 功能场图 | 同一扫描容器找完整的 AP/PA，两个方向都必须在目标 BOLD 之前。找不到会停止该被试，转换后发现同极性会警告并继续写出。 | 保留所有功能场图，按名义方向和 SeriesNumber 配对。对候选配对只核对 NIfTI 维度和 PE 极性，选链接时未限制同 Study 或静息／任务类别，也可能仅一侧早于 BOLD。首批 52 个目录的回放已证实错误关联。 |
| DWI 与事件 | 主 DWI 与反向 b=0 限定在同一源扫描容器。行为 CSV 按行数与时间独立排序。 | 主 DWI 和反向 b=0 各自选最长和最新，可能来自不同 Study。行为 CSV 同样独立排序，需额外绑定实际保留的 BOLD。 |

THU 也有重扫。历史 THU 定向验证排除过 74 文件的短 AP 场图，留下两方向各 192 文件的一对。THU 的现有任务态输入也记录到 335 卷 SST，两地均需按实际协议版本判断卷数。THU 对照依据本仓库当前脚本和既有记录，本次未重新读取 THU 原始 DICOM。

## 2026-11-23 首批共享目录审计

## 数据范围与计数单位

`X:\xuhaoshu\code\XY_dcm2bids` 存放 MATLAB 脚本和一份既有场图 QC 表。原始输入来自本机可访问的 `X:\湘雅核磁数据` 和 `X:\湘雅8月`。脚本配置的 `F:\BrainProject_XY` 在本机不可访问。既有 QC 表涉及 134 个标签，最晚至 2025 年 8 月，表中影像数量和判定口径独立于本次原始数据审计。

采集目录名用于标识本次处理单元。一个采集目录可能含多个 DICOM Study。影像按 `StudyInstanceUID`、`SeriesInstanceUID` 和 `SOPInstanceUID` 识别。一个 SOP 实例可能是二维切片、Siemens mosaic 整卷图像或多帧实例。一个 DICOM 序列也可能产出多个 NIfTI，例如不同平面的定位像。重复采集候选要求同一采集记录中出现同类序列且有不同的采集时间或 Study 来源。具有相同采集时间的普通和 `NORM` T1 应结合 `ImageType` 识别为同一次采集的不同重建。

原始层级包括 `MRIdata/DICOM`、`MRIdata/rawdata/DICOM`、`MRI_data/DICOM`、直接位于记录下的 `DICOM`，以及 MRI 容器下按序列命名的目录。数字编号导出子目录可同时含多个 Series UID，一个 Series UID 也可跨多个子目录。行为文件通常位于 `Psych/`，部分记录另有 `PHYSIO/`。

本次输出按采集记录保留来源，目录位于 `D:\XY_NIfTI_audit_20261123`。

```text
nifti/<采集记录>/series_<SeriesNumber>_<SeriesInstanceUID>[转换器后缀].nii.gz
                      series_<SeriesNumber>_<SeriesInstanceUID>[转换器后缀].json
                      series_<SeriesNumber>_<SeriesInstanceUID>[转换器后缀].bval/.bvec
records/<采集记录>/instances.csv, series.csv, nifti.csv, complete.json
logs/<采集记录>.log
record_summary.csv, series_manifest.csv, nifti_manifest.csv
repeated_sequences.csv, fieldmap_link_audit.csv, event_csv_inventory.csv
```

逐记录宽表 `record_summary.csv` 给出各模态和各 run 的数量。`series_manifest.csv` 与 `nifti_manifest.csv` 保存源 DICOM UID、NIfTI 维度、采集时间和相位编码元数据，梯度文件随对应扩散影像保留。

## 首批转换结果

首批覆盖原始目录标签从 2024 年 1 月至 8 月的 52 个采集记录。主共享目录有 37 个 ZIP 和 28 个同名展开目录，8 月共享目录有 16 个 ZIP。其中一份跨目录 ZIP 的成员路径、大小和 ZIP 内记录的 CRC 一致，因此两个共享目录合计保留 52 份来源。28 份展开目录中有 27 份与对应 ZIP 的可见文件路径和大小一致，另有一份在 ZIP 中多出 1 个 SST 影像实例。抽查两种来源中共有的 481 个文件，Study、Series、SOP UID 与影像矩阵一致。

51 个记录含影像，共 80 个 Study。27 个记录含 1 个 Study，19 个含 2 个，5 个含 3 个。编号 103 只有行为和生理文件。共有 198,012 个影像 DICOM 实例、1,249 个影像 Series UID、1,656 个 NIfTI 及同数的 JSON。另有 998 个 DICOM 结构化报告和 54 个 Siemens 私有非影像对象。24 个记录存在 SeriesNumber 复用，涉及 189 个「记录 × SeriesNumber」组合。475 个含影像的叶目录中有 405 个同时容纳多个 Series UID。

| 类型 | DICOM 序列 | NIfTI 文件 |
| --- | ---: | ---: |
| T1 / T2 | 194 | 194 |
| 静息态 BOLD | 164 | 164 |
| 任务态 BOLD | 153 | 153 |
| 功能 EPI 场图 | 210 | 209 |
| 扩散主序列和反向 b=0 | 108 | 108 |
| 定位像 | 204 | 612 |
| 扫描仪衍生图 | 216 | 216 |
| 合计 | 1,249 | 1,656 |

定位像按三个平面拆成三个文件，贡献了大部分文件数差异。51 个含影像记录的转换器输入计数均与独立的 SOP 清单一致，其中 50 个退出码为 0。1,248 个序列的转换器日志实例数与原始清单一致，记录 160 的静息 AP 场图为唯一未生成主批次 NIfTI 的序列。所有主批次 NIfTI 头可读取，NIfTI 与 JSON 一一对应。本表的文件数含记录 160 的异常静息 PA 产物，另外两张独立恢复影像单列在 `recovered_complete_volumes/`。

### 重复采集与完整性

- 23 个记录存在同协议、不同采集时间的重复采集，共 52 个「记录 × 序列类型」组合。BOLD 为 12 个记录、16 个组合，T1/T2 为 17 个记录、22 个组合，功能场图为 3 个记录、8 个组合，扩散为 3 个记录、6 个组合。同一记录可出现在多个类型中。
- 另有 40 个记录的 T1 均各有两个 Series UID，采集时刻一致且 `ImageType` 区分了普通和 `NORM` 重建。这些组合未计入重复采集。
- 静息 run 通常为 180 卷，nback、SST 和 switch 分别为 219、161 和 209 卷，BOLD 的 TR 均为 2 秒。编号 115 和 147 的 nback 分别有 19 和 12 卷的短扫描，随后各有 219 卷版本。编号 119 的 rest2 为 6 卷和 180 卷。编号 172 的 rest1 和 rest2 分别各有两个 180 卷版本。编号 174 的 SST 仅有 153 卷，现有最长规则会选中这段影像。重新采集的原因需查扫描记录。

### BIDS 规则回放

按 `nifti2bids_XY.m` 的现有规则从 NIfTI 和 JSON 重现了序列选择和场图配对。未发布 BIDS。

- 301 段被选中的 BOLD 中，266 段会被自动链接场图。50 段拟关联的场图与 BOLD 不在同一 Study，58 段的任务/静息标签不一致，35 段没有找到脚本定义的前置配对。单段 BOLD 可以命中多项风险。通过脚本配对规则的 EPI 场图中也有读出时间或仿射不同的组合。对同记录、同维度的 336 组场图进行体素逐值比较，未发现完全相同的图像。
- 54 个主 DWI 的 `.bval` 和 `.bvec` 与 130 卷逐一对应，梯度向量范数和主序列 b=0 检查均通过。51 个按现有规则选出的 DWI/反向 b=0 关联中，9 对的 `PhaseEncodingDirection` 未构成反向极性。扫描仪衍生扩散图有转换器方向和梯度告警，保留用于逐序列追溯。
- 按现有规则选出的 148 份 CSV 均有可解析触发时间，事件落在脚本选中影像的采集时长内。该检查基于扫描卷数与 TR。编号 113 有两个同为 219 卷的 nback 和两份完整的 nback CSV，仍需按扫描及任务日志核实是哪次影像触发了对应事件。

## 建议保留的设计

- 先全量转 NIfTI，再依据明确的序列选择规则组织到 BIDS。按 NIfTI 第四维检查 BOLD 长度，比直接按 DICOM 文件数更适合混合导出格式。
- `nifti2bids_XY.m` 写出前检查目标名是否冲突，以临时目录装配被试输出，并将缺少任务事件的情况标记为 `NEEDS_EVENTS`。`B0FieldIdentifier`、`B0FieldSource` 和 `IntendedFor` 可以同时保留，经核对后用于表达场图与目标影像的对应关系。[BIDS MRI 规范](https://bids-specification.readthedocs.io/en/v1.11.0/modality-specific-files/magnetic-resonance-imaging-data.html#expressing-the-mr-protocol-intent-for-fieldmaps)

## 原脚本中需要修正的逻辑

| 环节 | 现有依据与风险 | 建议用于正式 BIDS 的规则 |
| --- | --- | --- |
| 入口与来源发现 | `run_dicom2bids_XY.m` 配置 EFI 原始目录、输出目录和被试清单，并调用 `dicom2bids_EFI`，与目录中的 `dicom2bids_XY.m` 文件名不一致。两个批转换入口只枚举顶层展开目录，使用不同的命名正则。本批已出现 `XY_日期_编号_字母_数字` 的另一种顺序。 | 使用显式来源清单，记录 ZIP 与展开目录的对应关系，核对原始 ID 到 BIDS 标签的单射映射；保留 Study、采集时间和原路径用于追溯。 |
| DICOM 转换与完成判定 | 批脚本第一级使用 `-i y -f series_%s -w 1`，会滤去部分影像，发生输出同名冲突时覆盖。单被试入口使用 `-w 0`，冲突时跳过。`SourceFiles` 实际统计原始目录全部文件，易计入 PsychoPy 或 PHYSIO；输出文件总数可包含上次运行残留。 | 第一次转换保留全部可转换影像，使用 `SeriesInstanceUID` 防止复用序号产生冲突。用独立输出及日志核对 SOP 计数、序列映射、NIfTI 与 JSON 成对和转换退出码。[dcm2niix 参数](https://github.com/rordenlab/dcm2niix/blob/master/docs/source/dcm2niix.rst) |
| 重新采集与序列选择 | `nifti2bids_XY.m` 把同一任务或静息 run 归入一组，再用最长及最新排序；静息优先 180 卷，缺少完整版本时仍选最长。任务缺少协议卷数、事件对齐及图像 QC 门槛。`AcquisitionTime` 去除标点后作为数值排序，未考虑日期与小数位宽。DWI 主序列和反向 b=0 也分别选最长及最新。 | 先核对同一 Study/扫描段、协议和采集时间，再判定完整性、质量与配对；对截断扫描与并列候选保留人工复核状态。不同临床/研究访视的 `ses-` 映射依据采集记录确认。 |
| 功能场图配对 | `assignFieldmaps` 按 SeriesNumber 贪心取第一个反向名义标签，只核对 NIfTI 维度与 PE 符号是否相反。给 BOLD 找场图时以单张场图的序号为界，允许场图伙伴位于 BOLD 之后，也未核对 Study 和静息/任务组。 | 在同一 Study 和采集段内按协议与采集顺序建立完整配对。核对 `PhaseEncodingDirection`、有效读出时间、体素几何与目标协议。按采集意图链接 BOLD；有歧义或未通过检查的场图留在审计清单。`dir-AP/PA` 来自协议标签，实际索引轴与极性以元数据和图像几何为依据。[BIDS PEPOLAR 规范](https://bids-specification.readthedocs.io/en/v1.11.0/modality-specific-files/magnetic-resonance-imaging-data.html#case-4-multiple-phase-encoded-directions-pepolar) |
| 扩散场图与梯度 | 只要存在被选中的扩散 b=0，就写入相应的 B0 关联。脚本检查 `.bval/.bvec` 存在，缺少梯度项数、主 DWI 的 b=0 和反向极性与几何验证。 | 检查主 DWI 卷数、每卷对应的 b 值与三轴向量，以及主 DWI 与反向 b=0 的扫描来源、几何、极性和读出参数。 |
| 任务事件 | BOLD 与 CSV 分别按长度和时间选择。CSV 事件零点取首行 `MRI_Signal_s.started + MRI_Signal_s.rt`。脚本未验证保留的 BOLD 与事件属于同次启动，也未检查触发相对第一张存储 BOLD 的偏移及末次事件是否落在采集窗内。 | 按同次扫描的任务日志和触发匹配到每个保留的 BOLD run。确认序列保存的第一卷对应的时间零点，记录 dummy volume 处理及事件在采集窗内的覆盖情况。[BIDS Events 规范](https://bids-specification.readthedocs.io/en/v1.11.0/modality-agnostic-files/events.html) |

`check_XY_fmap_NIfTI.m` 在现有脚本中提供了读出时间和像素重复检查，但历史 QC 表不会约束 `nifti2bids_XY.m` 的配对或输出。即使不写 `IntendedFor`，纳入 BIDS 的 `_epi` 仍需满足必需元数据要求。正式发布前应逐条核对关联，并运行 BIDS Validator。

用记录 172 的两个 Study 中 `SeriesNumber=7` 的 rest2 与 nback 各取 3 个 mosaic 实例复现了同名问题。`series_%s` 配合 `-w 1` 时转换器打印覆盖警告，进程退出码为 0，磁盘只剩 nback。改用 `series_%s_%j` 和 `-w 2` 时同样的输入分别产出两张 NIfTI。记录 116 的原始 ZIP 还比已展开目录多 1 个 SST 影像实例，已采用 ZIP 补全。

记录 160 的静息场图存在真实缺片。两方向各计划 3 卷，每卷 64 层。PA 的各卷分别有 64、6、24 层，AP 分别有 8、64、64 层。全系列转换给 PA 生成了 47 层 × 2 卷的异常影像，AP 转换失败，退出码为 8。逐层核对了采集号和空间位置后，从原始 DICOM 另行提取了 PA 的 1 个完整卷和 AP 的 2 个完整卷。恢复文件位于 `recovered_complete_volumes/`，两者 JSON 均为 `j-`，仅作为恢复和核查产物。原始全系列计数及异常状态继续保留。该记录的任务场图两个方向各有完整的 3 卷，目标影像的对应关系仍须按相位编码与采集协议核对。
