# План разработки мультипроцессной подсистемы GPU Compute, драйверов и гетерогенного планировщика `cmdeck` (Научная математика `FFT / LinAlg` + ИИ `Qwen3-Coder`)

Этот документ задаёт **единый технический контракт и поэтапный план** разработки вычислительной подсистемы GPU в `cmdeck`:
1. **Вычислительных драйверов GPU (`NVIDIA`, `AMD`, `Intel`)** с полноценным **мультипроцессным разделением дискретных и встроенных видеокарт** (аппаратная изоляция памяти `MMU`, независимые очереди, вытеснение по приоритетам, квоты VRAM и изолированный Per-Context TDR).
2. **Целевой мульти-GPU топологии `iGPU = UI / Рендер` + `dGPU = Выделенный разделяемый вычислитель`** (с прозрачной поддержкой однокарточных систем `iGPU-only` и `dGPU-only`).
3. **Ускорения научной математики (`keel::fft`, `keel::linalg`, `numkit::Engine`)** — `1D/2D/3D FFT`, плотной и разреженной линейной алгебры (`BLAS` / `LAPACK`: `GEMM`, `TRSM`, `LU`, `Cholesky`, `QR`, `SVD` в `FP32`, `FP64` и комплексных `C64`/`C128`).
4. **Многопоточного Ring-3 в ядре `cmdeck` и гетерогенного планировщика ИИ (`keel::llm`)** под встроенного агента `m_lang` (`Qwen3-Coder`, см. [m_lang_agent_architecture.md](./m_lang_agent_architecture.md)).

> [!IMPORTANT]
> Все модули ядра и подгружаемые драйверы `*.drv` обязаны строго соблюдать конвенции `cmdeck`: бинарная граница `CMDECK_ABI` (`sysv_abi`, см. [abi.h](../../kernel/include/cmdeck/abi/abi.h) и [driver_abi.h](../../kernel/include/cmdeck/abi/driver_abi.h)), компиляция с `-fno-exceptions -fno-rtti`, правила `keel_enforce_guidelines` (`BAN_STL ON`, `BAN_RAW_INTS ALL`, `BAN_RAW_FLOATS ALL`), криптографическая подпись `DRVSIG01` (Ed25519) и детерминированные host-тесты поверх `GpuMmioIo` ([gpu_hal.h](../../kernel/include/cmdeck/kernel/gpu_hal.h)).

---

## 1. Общая архитектура мультипроцессного GPU Compute в `cmdeck`

Дискретный (и встроенный) GPU в `cmdeck` трактуется не как монопольное устройство одной программы, а как **разделяемый системный вычислительный ресурс ОС** (аналог концепции `MCDM` / `DRM Accel + DMA-BUF`), доступный одновременно и ядру (`numkit` в Ring-0), и множеству изолированных пользовательских процессов Ring-3 (`*.app`):

```mermaid
flowchart TD
    subgraph Clients["Потребители GPU Compute (одновременная работа)"]
        NK["Ring-0 / Shell: numkit::Engine (IdePage / m> : FFT, BLAS, LAPACK)"]
        APP_AI["Ring-3 процесс #1: /data/apps/qwen_agent.app (keel::llm)"]
        APP_SCI["Ring-3 процесс #2..N: научные / DSP / пользовательские *.app"]
    end

    SYS["Ring-3 Syscall ABI (GpuContext*, GpuBufferExport/Import, Threads, Futex, Huge2M, FsPread)"]
    HAL["Ring-0 GpuComputeHal (gpu_compute_hal.h: мультиконтексты, квоты VRAM, Per-Context TDR)"]
    IR["KeelGpuIr::Compute (FP32/FP64/Complex, FMA, BitRev, dp4a) + NativeIsa Fast-Path"]

    subgraph GPUs["Физические адаптеры (GpuPciCore — Display + Headless Compute)"]
        INT["Intel iGPU (UI Display + PPGTT48 + RCS0/CCS + BCS0 Copy)"]
        NV["NVIDIA dGPU (Headless или Display + GSP-RM + TSG/PDB MMU + QMD + Copy Engine)"]
        AMD["AMD dGPU/APU (Headless или Display + PSP/SMU + VMHUB + MEC HQD + SDMA)"]
    end

    NK -->|"Прямой Kernel GpuContext (0 syscall overhead)"| HAL
    APP_AI --> SYS
    APP_SCI --> SYS
    SYS -->|"HandleKind::GpuContext + Shm/VRAM Handles"| HAL
    HAL --> IR
    HAL --> INT
    HAL --> NV
    HAL --> AMD
```

---

## 2. Обязательные архитектурные требования к `GpuComputeHal` и драйверам

### 2.1. Топология `iGPU (Display/UI) + dGPU (Compute)` и независимое ядро `GpuPciCore`
* **Развязка `GpuPciCore` от активного `DisplayDriver`:** в целевой конфигурации монитор подключён к встроенной графике процессора (`iGPU`), а дискретная видеокарта (`dGPU`, PCI класс `0x0300` или `0x0302 3D Controller`) не имеет активных видеовыходов (`active_heads == 0`). Поэтому `NvidiaDisplayDevice` ([nvidia_display.h](../../drivers/include/cmdeck/drivers/nvidia_display.h)) или `AmdDisplayDevice` ([amd_display.h](../../drivers/include/cmdeck/drivers/amd_display.h)) штатно пропускают её при выборе экрана.
  * Для каждого найденного в системе GPU базовый PCI-слой регистрирует дескриптор физического устройства **`GpuPciCore`** (`BAR0`/`BAR1`/`BAR2`, MMIO-блокировки, MSI/MSI-X IRQ, таблица зарезервированных регионов VRAM экрана).
  * Если карта ведёт вывод экрана — `DisplayDriver` резервирует в `GpuPciCore` физические диапазоны скан-аута (`kMaxScanouts`), курсора и UI/GLES3 (`~256..512 МиБ`) и выставляет флаг `shares_engine_with_ui = true`.
  * Если карта работает в **headless-режиме** (чистый ускоритель расчётов) — `reserved_display_bytes = 0`, `shares_engine_with_ui = false`, и **100% физического VRAM** (за вычетом служебных таблиц страниц и микрокода `GSP-RM`/`PSP`) отдаётся вычислительным контекстам.
* **Никакого сброса активного скан-аута:** когда `*_compute.drv` подключается к карте с `shares_engine_with_ui = true`, инициализация вычислительных очередей не затрагивает регистры скан-аута (`NVDisplay`, `DCN/DCE`, `Intel Pipe`).
* **Двухфазная загрузка (`priority >= 50`):** поскольку микрокод (`GSP-RM` для NVIDIA, `PSP/SMU/MEC/SDMA` для AMD, `GuC` для Intel) хранится на `/data/firmware/...`, вычислительные драйверы инициализируются во второй фазе `DeviceManager` после монтирования `/data` через `CmdeckKernelApi::vfs_read_file_alloc`.

### 2.2. Полноценное разделение GPU между процессами (Изоляция, Вытеснение, Шаринг, TDR)
Дискретный и встроенный GPU обязаны безопасно обслуживать **несколько процессов и задач одновременно**:

1. **Аппаратная изоляция памяти каждого процесса (`Per-Context GPU MMU`):**
   * Каждый `GpuContext` получает собственное изолированное виртуальное адресное пространство GPU со своим корнем таблиц страниц (`49-bit PDB` в Instance Block у NVIDIA, `PPGTT48` у Intel, виртуальное пространство `PASID` с динамическим назначением `VMID 1..15` у AMD).
   * Процесс `A` физически не может прочитать или повредить матрицы и веса процесса `B`.
2. **Строго непривилегированные пользовательские кольца команд (`Non-Privileged Command Rings`):**
   * Аппаратный парсер команд контекста (`GPFIFO` / `MEC Indirect Buffer` / `BatchBuffer`) запускается строго с флагом **User / Non-Privileged** (режим виртуальной адресации `gpu_va`).
   * Таблицы страниц GPU модифицирует только ядро Ring-0. Поэтому даже на системах без активированного `IOMMU (VT-d / AMD-Vi)` пользовательский процесс не может подделать физический DMA-адрес и обратиться к памяти ядра или чужого процесса.
3. **Независимые аппаратные очереди на контекст и вытеснение (`CTA / Threadgroup Preemption`):**
   * Каждый `GpuContext` получает собственные аппаратные очереди (`TSG` с `Compute + Copy GPFIFO` у NVIDIA, `HQD` в `MEC` у AMD, контексты `GuC/Execlist` у Intel) с классом приоритета (`Realtime/UI`, `Interactive`, `Normal`, `Background`).
   * **По умолчанию используется вытеснение на границе рабочих групп (`CTA / Workgroup Preemption`):** оно требует **`0 байт`** дополнительной VRAM на контекст (в отличие от поинструкционного `CILP`, тратящего `8..32 МиБ` VRAM на каждый процесс) и переключает контексты за **`20..150 мкс`**.
   * **Адаптивное квантование без потерь throughput:**
     * Когда на выделенном `dGPU` (`shares_engine_with_ui == false`) считает **одна** тяжёлая задача (большой `DGEMM`, `Cholesky` или `3D FFT`), аппаратный планировщик отдаёт ей **100% вычислительных блоков без искусственной нарезки по 5 мс**.
     * Как только **второй** процесс отправляет работу в свой `Doorbell`, аппаратный `Runlist / MEC / GuC` автоматически делит время GPU квантами `~1..4 мс` с вытеснением по приоритету (интерактивный запрос в `m>` или FIM-автокомплит мгновенно получает слот поверх фонового батча).
     * Принудительное ограничение одного пакета `~5..10 мс` применяется **только** на том GPU, где `shares_engine_with_ui == true` (для гарантии стабильных 60 FPS оболочки на `TTY2`).
4. **Явный Zero-Copy обмен буферами в VRAM между процессами (`GpuBufferExport` / `GpuBufferImport`):**
   * По аналогии с `ShmObject` и `DMA-BUF`, процесс может экспортировать буфер VRAM в защищённый дескриптор ядра (`HandleKind::GpuBuffer`) и передать его по IPC другому процессу (например: `сбор сигнала -> FFT на dGPU -> ИИ-анализ/рендер`), отображая одни и те же физические страницы VRAM в таблицы страниц обоих `GpuContext` без копирования `VRAM -> RAM -> VRAM`.
5. **Учёт VRAM по процессам, квоты и кооперативное вытеснение кэшей (`VramPressure`):**
   * `GpuComputeHal` ведёт точный счётчик занятой VRAM по каждому `GpuContext`, поддерживает мягкие/жёсткие квоты (`max_vram_quota_bytes`) и делит аллокации на два класса:
     * **`Active / Pinned`** — рабочие матрицы и входные/выходные тензоры текущего расчёта;
     * **`Reclaimable Cache`** — буферы, которые процесс готов по запросу сбросить без поломки логики (закэшированные в VRAM слои/эксперты LLM в `qwen_agent.app`, пул scratch-буферов `FFT`/аллокатора `numkit`).
   * Когда новому процессу не хватает свободной VRAM под расчёт, `GpuComputeHal` рассылает сигнал `VramPressureEvent` держателям `Reclaimable`-страниц, эластично освобождая VRAM без `OutOfMemory`.
6. **Изолированный Per-Context TDR (сброс только зависшего контекста):**
   * Если шейдер одного процесса завис в бесконечном цикле и не уступает `CTA` по истечении таймаута вытеснения (`~2..5 с` на общем UI-GPU или настраиваемые `15..60 с` для тяжёлых научных ядер на выделенном `dGPU`), драйвер выполняет аппаратный сброс **только `TSG`/`HQD` виновного `GpuContext`**. Соседние процессы на этом же `dGPU` продолжают счёт и сохраняют свои данные в VRAM.

### 2.3. Две независимые аппаратные очереди в каждом контексте (`Compute` + `Async DMA Transfer`)
Для перекрытия вычислений и пересылки данных по PCIe каждый контекст поднимает **две параллельные очереди**:
1. **`GpuQueueKind::Compute`** — исполнение математических (`FFT`, `BLAS/LAPACK`) и нейросетевых ядер.
2. **`GpuQueueKind::Transfer`** — асинхронный аппаратный DMA-движок копирования (`SysMem <-> VRAM`, `VRAM <-> VRAM`, `VRAM Fill/Zero` через `Copy Engine` / `SDMA` / `BCS0`), работающий **одновременно** с шейдерными ядрами без участия АЛУ GPU и ядер CPU:
   * В задачах **линейной алгебры и ЦОС** обеспечивает **Out-of-Core пайплайны** (пока `Compute` считает `FFT` или панель `LU/Cholesky` над блоком `K`, `Transfer` параллельно закачивает блок `K+1` и выгружает готовый блок `K-1` на полной скорости PCIe `12..26 ГБ/с`).
   * В задачах **ИИ** обеспечивает **Double-Buffered Prefill Weight Streaming** для моделей, превышающих объём VRAM.

### 2.4. 64-битные Timeline Fences в памяти (Zero-Polling Sync)
Никакого блокирующего опроса MMIO-регистров между шагами алгоритма:
* Каждая очередь по завершении пакета атомарно записывает монотонно растущее 64-битное значение `u64 seq_no` по виртуальному адресу `gpu_va` когерентной страницы синхронизации (`End-Of-Pipe` / `ReleaseSemaphore`).
* **Синхронизация `GPU -> GPU`:** очередь `Compute` аппаратно ждёт `fence >= N` от очереди `Transfer` (или от очереди другого процесса при конвейерной обработке общего буфера) прямо в командном кольце GPU без пробуждения CPU.
* **Синхронизация `GPU -> CPU`:** короткий spin-wait (`< 15 мкс`) по shared-странице для быстрых операций, а для длинных матричных разложений и `Prefill`-батчей — сон потока на `WaitQueue` / `Futex`, пробуждаемый EOP-прерыванием.

### 2.5. Иерархия памяти: `2 MiB GPU Huge Pages`, `Pinned System DMA` и безопасный `PCIe ReBAR`
1. **Виртуальная память GPU с `2 MiB` страницами (`Big / Huge PTEs`):**
   * Выделение VRAM гранулами по **2 МиБ** (с фоллбэком на `64 КиБ / 4 КиБ`) под большие матрицы, буферы `FFT`, веса моделей и `Paged KV-Cache`. На массивах от сотен мегабайт до 24 ГБ это устраняет промахи внутреннего `GPU UTLB` и даёт `+10..20%` пропускной способности на `FFT` (особенно при strided-доступе по столбцам!) и `GEMV`.
2. **Импорт закреплённых страниц ОЗУ (`import_host_shm` / Zero-Copy GART):**
   * Отображение физических страниц `ShmObject` (или буфера ядра `numkit`, включая `2 MiB` Huge Pages) в `GPU VA` контекста с кэш-когерентным PCIe Snoop:
     * На встроенной графике (**UMA**) даёт **100% Zero-Copy** доступ к массивам в RAM.
     * На дискретных картах (**dGPU**) даёт прямой PCIe DMA без промежуточных bounce-буферов ядра.
3. **Аппаратно-безопасная поддержка `PCIe Resizable BAR` (`Ext Cap 0x0015`) в [pcie.cpp](../../kernel/src/bus/pcie.cpp):**
   * **Железный инвариант безопасности экрана:** по спецификации PCIe изменение размера BAR требует временно сбросить бит `MSE` (`Memory Space Enable` в `PCI_COMMAND`) и перепрограммировать окна `64-bit Prefetchable Base/Limit` родительского моста. Делать это на **активной видеокарте вывода UEFI GOP категорически запрещено** (`preserve_active_bars = true`), иначе мгновенно сорвётся живой скан-аут экрана.
   * **Безопасная активация на headless dGPU:** если прошивка BIOS/UEFI уже включила `ReBAR`, ядро сразу использует полное 64-битное окно на любом GPU. Если же BIOS оставил окно `256 МиБ`, динамическое расширение `Ext Cap 0x0015` в `pcie.cpp` выполняется **только для вторичных headless-ускорителей** (без активного UEFI GOP скан-аута) при условии достаточной 64-битной апертуры у родительского PCIe Root Port.
   * При активном `ReBAR` драйвер предоставляет изолированное по страницам Write-Combining окно (`map_wc`) под мелкие низколатентные пересылки (`< 2 мкс`), а при окне `256 МиБ` прозрачно использует `Transfer Queue`.

### 2.6. Вычислительные примитивы (`KeelGpuIr::Compute` + `NativeIsa`) под математику и ИИ
Двухслойная модель шейдеров покрывает и научные расчёты двойной/одинарной точности, и квантованный ИИ:

* **`KeelGpuIr::Compute` — обязательный 100% переносимый слой** ([gpu_ir.h](../../kernel/include/cmdeck/kernel/gpu_ir.h)):
  * **Геометрия запуска:** `workgroup_size[3]`, `LoadGlobalId`, `LoadLocalId`, `LoadWorkgroupId`, `LoadSubgroupLaneId`, `LoadSubgroupSize`.
  * **Типы данных и строгая IEEE-арифметика для `BLAS / LAPACK`:**
    * Базовые типы `f32`, **`f64` (`GpuIrBase::Float64`)**, `i32`, `u32` и векторные пары/четвёрки для комплексных чисел (`c64 = vec2<f32>`, `c128 = vec2<f64>`).
    * Инструкция **`Fma` (`fma(a, b, c)` для `f32` и `f64`)** со строгим одним округлением IEEE-754 — критична для численной устойчивости разложений `LU`, `Cholesky`, `QR`, `SVD` и метода сопряжённых градиентов.
  * **Примитивы для быстрого `FFT` (Stockham / Cooley-Tukey radix-2/4/8):**
    * **`BitReverseU32`** (компилируется в одну аппаратную инструкцию `BREV` на NVIDIA, `V_BFREV_B32` на AMD, `bfrev` на Intel);
    * Динамически индексируемые массивы в **`SharedMemory`** (`LDS` / `SLM` / `Shared`) с управлением шагом (padding для устранения 32-банковых конфликтов SRAM) + `WorkgroupBarrier` + опциональное расширенное окно `SharedMemory > 48 КиБ` (`64..100+ КиБ` на Turing/Ampere/Ada для расчёта длинных строк `1D/2D FFT` за один проход внутри SRAM чипа);
    * Быстрые тригонометрические/табличные операции чтения `twiddle`-множителей (`BufferLoadF32x2` / `BufferLoadF32x4`).
  * **Примитивы для квантованного ИИ и работы с буферами (`SSBO`):**
    * `BufferLoadU32`, `BufferLoadU32x4` (128-битная векторная загрузка), `BufferStoreU32`, `BufferStoreU32x4`, `BufferAtomicAddU32`;
    * `UnpackF16x2` / `PackF16x2` и **`IDot4S8` (`dp4a`: `int8x4 · int8x4 + int32 -> int32`)**;
    * Внутриварповые редукции и обмены (`SubgroupAddF32`, `SubgroupAddF64`, `SubgroupMaxF32`, `SubgroupShuffleXor`).
* **`ComputeProgramFormat::NativeIsa` — аппаратный турбо-слой для горячих ядер математики и ИИ:**
  * Специализированные микро-ядра под матричные и векторные блоки конкретной архитектуры (**NVIDIA SASS `HMMA / TF32 / DMMA / IMMA`**, **AMD `WMMA`**, **Intel `DPAS`**):
    1. **Научная математика:** плотные блочные `SGEMM`, `CGEMM`, `TF32-GEMM`, `DGEMM`, треугольный решатель `TRSM` и базовые `Radix-FFT` ядра.
    2. **Нейросети:** квантованные `GEMM (Q4_K / Q8_0)` и `FlashAttention`.
  * При старте драйвер за `~2 мс` верифицирует `NativeIsa`-ядра на тестовой матрице `64x64` и `256-pt FFT` против эталона `KeelGpuIr::Compute` и при расхождении или старом чипе автоматически откатывается на переносимый `KeelGpuIr::Compute`.

### 2.7. Паспорт возможностей устройства (`GpuComputeCaps`)

```cpp
struct GpuComputeCaps {
    GpuBackendKind backend = GpuBackendKind::None;
    u16 pci_vendor_id = 0u;
    u16 pci_device_id = 0u;
    u32 arch_code = 0u;                    // Напр. sm_75/86/89, gfx1030/1100, gen12

    bool is_uma_shared_ram = false;        // true для iGPU (Zero-Copy RAM), false для dGPU
    bool shares_engine_with_ui = false;    // true если этот же GPU ведёт экран/UI (нужен 5..10 мс QoS)
    bool supports_multi_context = false;   // Аппаратная изоляция MMU + независимые очереди процессов
    bool supports_preemption = false;      // Аппаратное CTA/Workgroup вытеснение между процессами
    bool supports_buffer_share = false;    // Zero-copy шаринг буферов VRAM между процессами по хендлу
    bool has_async_transfer = false;       // Независимый DMA Copy Engine / SDMA / BCS0
    bool has_rebar_full = false;           // Весь VRAM доступен через CPU WC BAR

    bool has_fp16_alu = false;
    bool has_fp64_alu = false;             // Аппаратная поддержка IEEE-754 double (f64)
    u32 fp64_rate_denom = 0u;              // Темп FP64 относительно FP32 (напр. 2, 32, 64; 0 = нет f64)
    bool has_int8_dp4a = false;            // Аппаратный dot4(i8x4, i8x4)
    bool has_matrix_cores = false;         // Tensor Cores (FP16/TF32/FP64/INT8) / WMMA / XMX
    bool supports_2m_pages = false;
    bool supports_native_isa = false;

    u64 total_vram_bytes = 0u;             // Полный физический VRAM (или лимит UMA)
    u64 reserved_display_bytes = 0u;       // Занято DisplayDriver + UI (0 на headless dGPU!)
    u64 usable_vram_bytes = 0u;            // Доступный пул VRAM для всех GpuContext
    u64 cpu_visible_bar_bytes = 0u;        // Размер CPU-видимого окна BAR

    u32 compute_units = 0u;                // SM / CU / WGP / EU Subslices
    u32 subgroup_size = 32u;               // 32 (NV / RDNA wave32), 64 (GCN), 16 (Intel)
    u32 max_workgroup_threads = 1024u;
    u32 max_shared_mem_bytes = 49152u;     // Базовый гарантированный лимит Shared/LDS/SLM (48 КиБ)
    u32 max_optin_shared_mem_bytes = 0u;   // Расширенное окно Shared/SRAM под FFT/GEMM (64..164 КиБ)
};
```

### 2.8. Пакетная отправка (`Command Batching`) и двойной вход (`Ring-0` + `Ring-3`)
* **Единый батч за один удар в `Doorbell`:** `GpuComputeHal::submit_batch` принимает `ArrayRef<GpuComputeCmd>` (серию запусков ядер `FFT`/`GEMM`/слоёв LLM, барьеров, DMA-копирований и операций `TimelineFence`) и укладывает их в один непрерывный сегмент кольца контекста.
* **Два равноправных режима владения `GpuContext`:**
  1. **Kernel Context (`Ring-0`)** — позволяет встроенному в оболочку `numkit::Engine` (`IdePage`, консоль `m>`) вызывать `FFT` и линейную алгебру на `dGPU` напрямую без накладных расходов системных вызовов.
  2. **Process Context (`Ring-3`, `HandleKind::GpuContext`)** — дескрипторный доступ через сисколлы для любых изолированных приложений `*.app` (`qwen_agent.app`, пользовательских расчётных сервисов).

### 2.9. Шесть жёстких системных инвариантов чистоты и безопасности в ядре `cmdeck`
1. **Никаких C++ `vtable` через границу загружаемых `*.drv` — только POD-таблица с `CMDECK_ABI`:**
   * На `x86_64` `BOOTX64.EFI` использует `ms_abi`, а ELF64 `*.drv` — `sysv_abi`. Бинарный контракт драйвера оформляется строго как POD-структура `struct CmdeckGpuComputeOps` с атрибутом `CMDECK_ABI` и полями `abi_version` / `struct_size` (по образцу `CmdeckKernelApi` в [driver_abi.h](../../kernel/include/cmdeck/abi/driver_abi.h)).
2. **Единый владелец PCI-устройства (`GpuPciCore` без конфликта `Display` и `Compute`):**
   * `GpuPciCore` создаётся на этапе PCI-перечисления для всех GPU (и активных дисплейных, и headless dGPU). Дисплейный драйвер и подгружаемый `*_compute.drv` координируют доступ к регистрам, прерываниям и VRAM строго через `GpuPciCore`.
3. **Непривилегированные кольца + строгий порядок очистки при смерти процесса (Zero DMA Use-After-Free):**
   * Все пользовательские командные кольца работают только по виртуальным `gpu_va`, а импортированные `ShmObject` и разделяемые `GpuBuffer` удерживают атомарный `dma_pin_count`.
   * При завершении/`kill` процесса деструктор `HandleKind::GpuContext` в [process.cpp](../../kernel/src/kernel/process.cpp) строго по порядку: **(а)** останавливает/сбрасывает аппаратные очереди (`TSG`/`HQD`) только этого контекста, **(б)** очищает его таблицы страниц GPU и сбрасывает TLB данного `PDB`/`VMID`, **(в)** снимает `dma_pin_count` и освобождает физические страницы.
4. **Барьеры памяти перед `Doorbell` (`WC` и Non-Coherent DMA):**
   * Любая запись команд в кольцо или данных в WC-окно `ReBAR` завершается `dma_wmb()` (`sfence` на `x86_64`, `dsb ishst` на `aarch64`, см. [dma.h](../../kernel/include/cmdeck/kernel/dma.h)) строго до записи в MMIO/Usermode `Doorbell`.
5. **Динамическая виртуализация дефицитных аппаратных слотов внутри драйвера:**
   * Аппаратные ограничения конкретного вендора (например, всего 15 пользовательских `VMID` у AMD) скрываются внутри драйвера через динамическое мультиплексирование активных контекстов и не ограничивают число процессов с `GpuContext` в ОС.
6. **Нейтральность `GpuComputeHal` к предметной области:**
   * В `GpuComputeHal` и `*.drv` нет хардкода под конкретную нейросеть или конкретный размер `FFT` — это чистый универсальный вычислительный слой ядра.

---

## 3. Специфика реализации драйверов по вендорам (`Intel`, `NVIDIA`, `AMD`)

### 3.1. Доработка `Intel Xe Compute` ([intel_gpu.h](../../drivers/include/cmdeck/drivers/intel_gpu.h)) — Эталонный первый бэкенд
* Поверх уже реализованных в `cmdeck` `IntelPpgtt48`, `m_rcs0`, `m_bcs0`, загрузчика `GuC` и `compile_intel_eu_shader` добавляются:
  * Изолированный `IntelPpgtt48` и аппаратный контекст `RCS0/CCS` + `BCS0` на каждый `GpuContext`;
  * Пакеты `GPGPU_WALKER` / `COMPUTE_WALKER` с конфигурацией `SLM` (`Shared Local Memory`) и барьеров для `FFT`/`GEMM`;
  * Асинхронное копирование `XY_FAST_COPY_BLT` / `MI_COPY_MEM_MEM` + 64-битный `MI_FLUSH_DW` timeline fence в `m_bcs0`.
* На связке `Intel iGPU + дискретная карта` `IntelGpuDevice` ведёт 60 FPS рендер оболочки (и при необходимости UMA-вычисления), пока тяжёлая математика и ИИ работают на `dGPU`.

### 3.2. Драйвер `NVIDIA Compute` (вокруг [nvidia_display.h](../../drivers/include/cmdeck/drivers/nvidia_display.h) и [nvidia_chip.cpp](../../drivers/src/video/nvidia/nvidia_chip.cpp))
* **Архитектуры:** Turing (`TU10x/TU11x`), Ampere (`GA10x`), Ada Lovelace (`AD10x`) — как в headless-режиме второго GPU, так и при активном `NvidiaDisplayDevice`.
* **Инициализация `GSP-RM` (`/data/firmware/nvidia/<chip>/`):** подъём RISC-V сопроцессора GSP по открытому RPC-протоколу (`MIT` документация `open-gpu-kernel-modules` / `open-gpu-doc`) для управления частотами/питанием dGPU, аллокации `TSG` и изоляции существующего скан-аута `NVDisplay` (если экран активен на этой карте).
* **Мультипроцессная память (`GV100+ MMU`):** отдельный 49-битный `PDB` (`PDB -> PML4 -> ...`) на каждый `GpuContext` с поддержкой `2 MiB` Big Pages (`VidMem` и `SysMemCoh`) и маппингом разделяемых `GpuBuffer` в несколько `PDB`.
* **Мультипроцессные очереди (`TSG` + `GPFIFO` + `Usermode Doorbell`):**
  * На каждый `GpuContext` выделяется изолированная `TSG` (Time-Slice Group) в аппаратном `Runlist` с режимом **`CTA-level Preemption`**, настраиваемым весом/приоритетом и двумя каналами: `Compute` (`0xC5C0` / `0xC7C0` / `0xC9C0`, запуск через **QMD** + расширенное окно Shared Memory до `64..100+ КиБ` + 64-bit `Release` семафор) и `Async Copy Engine` (`0xC5B5` / `0xC7B5`, `LAUNCH_DMA`).
  * При зависании шейдера — точечный `TSG Reset` через `GSP-RM` без затрагивания соседних `TSG`.
* **Кодогенерация:** транслятор `KeelGpuIr::Compute -> SASS` (по открытым таблицам кодирования `NAK`/`NVK`) + `NativeIsa` микро-ядра (`SGEMM`/`TF32`/`HMMA`/`IMMA`/`__dp4a` и `Radix-FFT`).

### 3.3. Драйвер `AMD Compute` (вокруг [amd_display.h](../../drivers/include/cmdeck/drivers/amd_display.h) и [amd_ip_discovery.cpp](../../drivers/src/video/amd/amd_ip_discovery.cpp))
* **Архитектуры:** GCN 4/5 (Polaris, Vega) и RDNA 1 / 2 / 3 / 3.5 (`gfx1010`..`gfx1150`) — дискретные Radeon и встроенные Ryzen APU.
* **Реалистичный подъём железа (`PSP` + `SMU/PMFW` + `MEC/SDMA` из `/data/firmware/amdgpu/`):**
  * На дискретных картах RDNA прямая загрузка микрокода с хоста закрыта аппаратным процессором безопасности, а частоты зажаты на загрузочных `~300 МГц`. Поэтому драйвер штатно поднимает **PSP** (загрузка подписанных образов `MEC` и `SDMA` через `TMR`) и **SMU / PMFW** (управление питанием и вывод dGPU на рабочие boost-частоты `2.0..2.6+ ГГц`), не нарушая работу `DCN` при активном экране.
* **Мультипроцессная память (`GMC` + `VMHUB` + виртуализация `VMID`):**
  * Каждый `GpuContext` владеет собственной 4-уровневой таблицей страниц (`PASID`) с `2 MiB` PDE-страницами VRAM и `System/Snooped` PTE.
  * Аппаратные слоты `VMID 1..15` динамически назначаются планировщиком драйвера активным контекстам (с автоматическим flush `VMHUB TLB` при смене `PASID` на слоте), снимая лимит в 15 процессов.
* **Очереди и вытеснение:** независимые `HQD` в `MEC` (`PACKET3_DISPATCH_DIRECT`, `PACKET3_ACQUIRE_MEM`, `PACKET3_RELEASE_MEM` 64-bit EOP fence, вытеснение на границе волн/групп и `CWSR`) + асинхронный `SDMA0` (`SDMA_OP_COPY`, `SDMA_OP_POLL_REGMEM`, `SDMA_OP_FENCE`) + точечный сброс очереди (`HQD Unmap/Reset`) при Per-Context TDR.
* **Кодогенерация:** `KeelGpuIr::Compute -> RDNA (wave32) / GCN (wave64)` (`LDS` для `FFT`/`GEMM`, `V_BFREV_B32`, `V_FMA_F32`/`F64`, `V_DOT4_I32_I8`, `DPP`) + `NativeIsa` (`WMMA` на RDNA3+).

---

## 4. Планирование математических (`FFT / LinAlg`) и ИИ (`keel::llm`) нагрузок

### 4.1. Диспетчеризация научной математики (`keel::fft`, `keel::linalg`, `numkit::Engine`)
Чтобы вызов `fft(X)`, `A * B`, `chol(A)`, `qr(A)` или `A \ b` всегда выбирал самый быстрый путь без накладных расходов PCIe на мелких массивах, математический диспетчер использует `GpuComputeCaps`:
1. **Порог окупаемости запуска (`CPU SIMD vs dGPU`):**
   * Мелкие задачи (например, `1D FFT <= 4096 точек` одиночным вызовом или матрицы `N < 128..192`) выполняются мгновенно на **CPU (`Highway AVX2 / AVX-512 / NEON`)** за единицы микросекунд без латентности PCIe и `Doorbell`.
   * Крупные и батчевые задачи (`батчевый STFT / 1D FFT >= 64K..16M точек`, `2D/3D FFT`, плотные матрицы `N >= 256..32768`) автоматически маршрутизируются на **выделенный `dGPU`** (или `UMA iGPU`, если `dGPU` отсутствует).
2. **Умный роутинг двойной точности (`FP64`):**
   * На потребительских видеокартах темп `FP64` часто составляет `1:64` от `FP32` (`fp64_rate_denom == 64`), но пропускная способность памяти GDDR6/X (`500..1000 ГБ/с`) всё равно в **8–15 раз выше** DDR4/DDR5.
   * Поэтому **Memory-Bound операции в `FP64`** (большие `1D/2D/3D Complex128 FFT`, разреженное умножение `SpMV`, векторизованные `AXPY`/`DOT`) выгодно идут на `dGPU`, а для **Compute-Bound `DGEMM` / `LAPACK`** планировщик сравнивает реальные `FP64 GFLOPS` карты (`compute_units / fp64_rate_denom`) с `AVX-512` пулом CPU и выбирает быстрейший (либо гибридное расщепление панелей `Look-Ahead LU/Cholesky`: факторизация узкой панели на CPU + обновление большой хвостовой подматрицы на GPU).
3. **Кэш планов `FFT` и пул рабочих буферов (`Reclaimable Scratch Pool`):**
   * Предрассчитанные `twiddle`-таблицы и временные рабочие буферы `FFT`/`LAPACK` кэшируются в контексте `numkit` с флагом `Reclaimable`: повторные вызовы `fft()` работают без единой аллокации таблиц страниц GPU (`0 мкс` на память), но при нехватке VRAM соседнему процессу пул мгновенно поджимается.

### 4.2. Принципы распределения ресурсов ИИ-рантайма (`keel::llm`) и кооперация в мультипроцессной среде
1. **Приоритет размещения в VRAM (по полезности каждого байта):**
   * **№1:** `Paged KV-Cache` (`Q8_0`, страницы по 256 токенов) + проекции `Attention (Wq, Wk, Wv, Wo)` + `LM_Head`.
   * **№2:** Плотные слои `SwiGLU FFN` (для Dense-моделей) или `Frequency-LRU` кэш самых частых «кодерских» экспертов (для MoE `Qwen3-Coder-30B-A3B`) — **маркируются как `Reclaimable VRAM`**, чтобы при запуске огромного `SVD` или `3D FFT` в `numkit` или внешнем `*.app` ИИ-сервис эластично уступил часть VRAM под математику без падения сессии.
   * **№3:** `Token Embeddings` (~0.5–0.7 ГБ) переезжают в VRAM только при полном избытке свободной видеопамяти (`12–16+ ГБ`).
2. **Три механизма параллельной работы без простоев:**
   * **Double-Buffered DMA Streaming на `Prefill`** через `Transfer Queue` параллельно с `Compute Queue`.
   * **Внутрислойное расщепление (`Intra-Layer Concurrent Split`) на `Decode`** (`GPU || CPU`).
   * **Спекулятивное декодирование (`Draft-on-GPU + Batched Verify`)** с микро-моделью `Qwen3-0.6B`.
3. **Честная мультипроцессная кооперация на общем `dGPU`:**
   * Очереди `numkit` и интерактивных математических задач работают с приоритетом `Interactive`, а фоновые задачи агента — `Normal`: короткие вызовы `fft()` / `m_eval` пролетают через аппаратное вытеснение на `dGPU` без ожидания завершения длинного батча, а при тяжёлом расчёте потоки инференса уступают CPU на `FutexWait` и отдают `Reclaimable`-страницы VRAM по сигналу `VramPressureEvent`.

### 4.3. Пользовательские режимы вычислений (`ComputePolicy` в `SettingsPage`, `IdePage`, консоли `m>`)
* **`Auto (Smart Multi-GPU & Hybrid)`** *(по умолчанию)* — если в системе есть `iGPU + dGPU`, рендер оболочки закрепляется за `iGPU`, а математика `numkit` и ИИ разделяют `dGPU` (с подключением пула потоков CPU при гибридном инференсе).
* **`CPU Only`** — `0 МБ VRAM`, работает только пул потоков CPU (`Highway AVX2 / AVX-512 / NEON`). Эталон точности и экономия батареи ноутбука.
* **`GPU Only (Strict VRAM)`** — 100% расчёта/модели строго в VRAM выбранного GPU (напр. `dGPU #1`); ядра CPU и шина RAM полностью свободны. Включает pre-flight проверку квоты памяти.
* **`Hybrid: VRAM Max + CPU Spillover`** — максимальное использование доступной квоты VRAM + DMA-стриминг + параллельный счёт на CPU.
* **`Hybrid: MoE Balanced (Attention GPU / Experts CPU)`** — экономичный профиль под `Qwen3-Coder-30B-A3B` (`~3 ГБ VRAM` на dGPU, остальная VRAM полностью свободна под большие матрицы и `FFT` других процессов!).
* **`Custom (Manual)`** — ручной выбор адаптера (`GPU #0 iGPU`, `GPU #1 dGPU`, `Multi-GPU`), квот `Max VRAM / Max RAM` на процесс, числа потоков CPU, длины контекста (`4k..64k`) и `Speculative Draft`.

### 4.4. Сводная матрица профилей оборудования (ИИ + параллельный резерв под математику)

| GPU VRAM | CPU RAM | Оптимальная связка ИИ | Работа в `Auto` и сосуществование с математикой (`FFT / LinAlg`) |
| :--- | :--- | :--- | :--- |
| **4 ГБ** | 16 ГБ | `Qwen3-8B` (`Q4_K_M`, ~4.9 ГБ) | ~3.2 ГБ в VRAM (`Reclaimable` FFN), ~1.7 ГБ в RAM; при запуске крупных `FFT`/`GEMM` часть FFN эластично уступает VRAM расчёту. |
| **4 ГБ** | 32+ ГБ | `Qwen3-Coder-30B-A3B` (~17.5 ГБ) | `Attention + KV + LM_Head` (~3.1 ГБ) в VRAM, MoE-эксперты в RAM; `~0.8+ ГБ` VRAM всегда свободны под быстрые `FFT`/`BLAS`. |
| **6–8 ГБ** | 16–32 ГБ | `Qwen3-8B` *(или `30B-A3B` при 32 ГБ)* | `Qwen3-8B` целиком в VRAM (или `30B-A3B` с `Reclaimable` кэшем топ-экспертов), мгновенно делится 2–4 ГБ VRAM с параллельными процессами. |
| **12 ГБ** | 32+ ГБ | `Qwen3-14B` (~8.5 ГБ) **+ `0.6B` Draft** | Полный стек ИИ в VRAM + **3.5 ГБ свободной VRAM постоянно** под большие матрицы (`[8192×8192]`) и батчевые `FFT` параллельных процессов. |
| **16–24+ ГБ** | 32–64+ ГБ | `Qwen3-Coder-30B-A3B` / `32B` **+ Draft** | Вся 30B/32B модель + `64k KV` в VRAM; `Reclaimable`-кэш экспертов позволяет соседним научным процессам забирать до 8–12 ГБ VRAM на лету. |

---

## 5. Доработки ядра и `cmdeck/sdk` для мультипроцессного GPU и многопоточного Ring-3

В [syscall_abi.h](../../kernel/include/cmdeck/abi/syscall_abi.h), [process.cpp](../../kernel/src/kernel/process.cpp), [pcie.cpp](../../kernel/src/bus/pcie.cpp) и `cmdeck/sdk` добавляются:

| Подсистема | Что добавляем | Назначение |
| :--- | :--- | :--- |
| **Ядро PCI GPU (`GpuPciCore`)** | Универсальная привязка всех `0x03xx` GPU (Display + Headless) | Работа вторичных дискретных карт без подключённого монитора рядом с дисплейным iGPU. |
| **Мультипроцессный GPU ABI** | `GpuEnum`, `GpuContextCreate(gpu_id, priority, quota)`, `GpuBufferOp`, `GpuBufferExport`, `GpuBufferImport`, `GpuProgramCreate`, `GpuSubmitBatch`, `GpuFenceWait`, `GpuPollPressure` | Изолированные контексты процессов на общем dGPU, zero-copy передача VRAM-буферов между процессами и кооперативное освобождение кэшей. |
| **Безопасный `PCIe ReBAR`** | Чтение `Ext Cap 0x0015` в [pcie.cpp](../../kernel/src/bus/pcie.cpp); динамический resize только на **headless secondary dGPU** (без гашения активного GOP экрана) | Прямой WC-доступ ко всему VRAM дискретного ускорителя без риска погасить экран загрузки. |
| **Ring-3 Потоки + TLS** | `ThreadSpawn`, `ThreadExit`, `ThreadJoin`, `ThreadSetAffinity`, `ThreadSetPriority` + `FS_BASE` / `TPIDR_EL0` | Многопоточный `WorkerPool` для научных и ИИ-приложений `*.app`, изоляция ядер под UI. |
| **Синхронизация** | `FutexWait`, `FutexWake` (поверх `bare_futex_*` в [sched.h](../../kernel/include/cmdeck/kernel/sched.h)) | Низколатентное ожидание `TimelineFence` и барьеров потоков. |
| **Память (`2 MiB Huge Pages`)** | Флаг `kSysVmHuge2M` в `VmAlloc` / `ShmMap`, снятие лимита `kMaxShmPagesPerMap = 4096` (16 МиБ) | Размещение многогигабайтных матриц и моделей без промахов CPU/GPU TLB и прямой DMA-импорт. |
| **Быстрый файловый I/O** | `FsPread(fd, offset, buf, len)` блоками по 2–4 МиБ (вместо 4 КиБ bounce) | Быстрая загрузка датасетов HDF5/бинарных матриц и весов `.gguf` с `/data` (NVMe / exFAT). |
| **SIMD контекст** | Расширение `XSAVE` в [gdt_idt.cpp](../../kernel/src/arch/x86_64/gdt_idt.cpp) под `AVX-512` (`XCR0[5..7]`), мультитаргет Highway | Пиковая скорость CPU-части `FFT`, `DGEMM` и гибридного ИИ (`AVX2+FMA`, `AVX-512`, `NEON`). |

---

## 6. Этапы реализации и критерии приёмки («Compute & AI-Ready Gate»)

### Порядок этапов
1. **Этап 1 (Ядро, HAL, IR и Софтварный эталон):**
   * `GpuPciCore` + контракт `gpu_compute_hal.h` (мультиконтексты, квоты, шаринг буферов, Kernel + Ring-3 вход);
   * Расширение `KeelGpuIr::Compute` (`FP64`, `FMA`, `BitReverseU32`, `SharedMemory`, `IDot4S8`, subgroup ops) + референсный хостовый/CPU-исполнитель для 100% детерминированных unit-тестов;
   * Многопоточный Ring-3 (`Threads`, `Futex`, `2M HugePages`, `FsPread`) в ядре и `cmdeck/sdk`.
2. **Этап 2 (Первый железный бэкенд `Intel Xe` + Математическое ядро `FFT / GEMM`):**
   * Безопасный `PCIe ReBAR` + мультиконтекстный `Intel Xe Compute` (поверх готовых `PPGTT48`, `RCS0`, `BCS0`, `intel_eu_codegen`);
   * Базовые GPU-библиотеки **`keel::fft` (`1D/2D Complex FFT`)** и **`keel::linalg` (`SGEMM / CGEMM / Cholesky`)** с подключением в `numkit::Engine` + базовый рантайм `keel::llm`.
3. **Этап 3 (Вычислительный драйвер `NVIDIA dGPU` — целевой ускоритель математики и ИИ):**
   * `nvidia_compute.drv` для Turing / Ampere / Ada (headless dGPU при активном iGPU + режим совмещения с `NvidiaDisplayDevice`): `GSP-RM`, 49-bit `PDB` на процесс, `TSG` с `CTA Preemption`, `Compute QMD` (расширенный `SharedMemory` под `FFT`/`GEMM`), `Async Copy Engine` и `SASS / Tensor Core` fast-path.
4. **Этап 4 (Вычислительный драйвер `AMD dGPU / APU`):**
   * `amd_compute.drv` для RDNA / GCN: `PSP + SMU/PMFW` (вывод dGPU на полные boost-частоты и загрузка микрокода), `GMC/VMHUB` с динамической виртуализацией `VMID 1..15`, `MEC HQD`, `SDMA0` и кодогенератор `RDNA/GCN + WMMA`.
5. **Этап 5 (Полная интеграция мультипроцессной экосистемы):**
   * Бесшовная совместная работа `numkit::Engine` (GPU `FFT`/`LinAlg`), фонового Ring-3 сервиса `qwen_agent.app` и пользовательских `*.app` на общем `dGPU` с панелью мониторинга процессов/VRAM в `SettingsPage` и консоли `m>`.

*(Примечание: порядок Этапов 3 и 4 выбран прагматично — `NvidiaDisplayDevice` и `nvidia_chip.cpp` уже в репозитории, а на NVIDIA `TSG + 49-bit PDB` аппаратно даёт тысячи контекстов без виртуализации 15 слотов `VMID`).*

### Семь приёмочных тестов («Compute & AI-Ready Gate») для каждого GPU-драйвера
Драйвер `Intel`, `NVIDIA` или `AMD` считается принятым после прохождения всех 7 тестов на реальном железе (включая связку `iGPU экран + dGPU счёт`):

1. **`Test 1 — Topology, Caps & VRAM Quota Accounting`:** корректная работа как в режиме `shares_engine_with_ui = true` (экран защищён), так и на **headless dGPU** (`reserved_display_bytes == 0`), аллокация/освобождение `2 MiB` страниц до 95% VRAM, проверка квот и сигнала `VramPressureEvent`.
2. **`Test 2 — Async DMA & Compute Overlap`:** пересылка 512 МиБ `Pinned Shm <-> VRAM` через `Transfer Queue` (`CE`/`SDMA`/`BCS0`) с проверкой `CRC32` параллельно с вычислениями на `Compute Queue` по 64-битному `TimelineFence` без участия CPU.
3. **`Test 3 — Scientific FFT Accuracy & Throughput`:** `1D` (`N = 1024 .. 16 777 216`) и `2D` (`[4096 × 4096]`) комплексный прямой/обратный `FFT -> IFFT` (`c64` и `c128` при наличии `FP64`) сходится с эталоном `numkit` CPU (`относительная ошибка L2 < 1e-6` для `FP32` и `< 1e-13` для `FP64`) без банковых конфликтов `SharedMemory`.
4. **`Test 4 — Dense Linear Algebra (`SGEMM / DGEMM / Cholesky`)`:** умножение матриц `[4096 × 4096]` и разложение Холецкого положительно определённой матрицы сходятся с IEEE-эталоном CPU (строгий `FMA`) и достигают устойчивой высокой утилизации АЛУ / Tensor Cores.
5. **`Test 5 — Quantized AI Kernels (`Q4_K_M`, `Q8_0`, `RMSNorm + RoPE`)`:** матрично-векторное и матрично-матричное умножение `[4096 × 4096]` в режимах `Decode (batch=1)` и `Prefill (batch=512)` сходится с `Highway CPU` (`max_abs_err < 1e-3`) и достигает **`>= 65..75%` паспортной пропускной способности VRAM** на `GEMV`.
6. **`Test 6 — Multi-Process Isolation, Zero-Copy Share & Preemption`:** два независимых Ring-3 процесса + Ring-0 `numkit` одновременно нагружают один `dGPU`:
   * попытка чтения по невалидному `gpu_va` в процессе `A` не затрагивает память процесса `B`;
   * передача буфера VRAM из процесса `A` в процесс `B` через `GpuBufferExport/Import` работает без копирования через RAM;
   * короткий `Interactive` `FFT` вытесняет длинный `Background` `GEMM` с латентностью старта `< 2..5 мс`.
7. **`Test 7 — Per-Context TDR & 60 FPS UI Stability`:** процесс `A` намеренно запускает бесконечный цикл `while(true)` в шейдере во время активного счёта `FFT` в процессе `B` и работы UI на `TTY2`: драйвер по таймауту сбрасывает **только контекст процесса `A`** (возвращая ему `GpuContextLost`), процесс `B` завершает `FFT` без ошибок и потери VRAM, а экран `Command Deck` не теряет ни одного кадра.
