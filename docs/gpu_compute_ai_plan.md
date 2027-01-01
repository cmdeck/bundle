# План разработки GPU Compute драйверов, подсистемы ядра и планировщика нагрузки `cmdeck` под встроенный ИИ (`Qwen3-Coder`)

Этот документ задаёт **технический контракт и поэтапный план** для агента/разработчика, реализующего вычислительные драйверы GPU (`AMD`, `NVIDIA`, `Intel`), расширения многопоточного Ring-3 в ядре `cmdeck` и гетерогенный планировщик инференса (`keel::llm`), чтобы встроенный ИИ-агент программирования `m_lang` (`Qwen3-Coder`) эффективно утилизировал любые конфигурации `CPU (16..64+ ГБ RAM) + GPU (4..24+ ГБ VRAM)`.

> [!IMPORTANT]
> Все модули ядра и подгружаемые драйверы `*.drv` обязаны строго соблюдать конвенции `cmdeck`: бинарная граница `CMDECK_ABI` (`sysv_abi`, см. [abi.h](../../kernel/include/cmdeck/abi/abi.h) и [driver_abi.h](../../kernel/include/cmdeck/abi/driver_abi.h)), компиляция с `-fno-exceptions -fno-rtti`, правила `keel_enforce_guidelines` (`BAN_STL ON`, `BAN_RAW_INTS ALL`, `BAN_RAW_FLOATS ALL`), криптографическая подпись `DRVSIG01` (Ed25519) и детерминированные host-тесты поверх `GpuMmioIo` ([gpu_hal.h](../../kernel/include/cmdeck/kernel/gpu_hal.h)).

---

## 1. Общая архитектура взаимодействия ИИ-рантайма с драйверами

```mermaid
flowchart TD
    UI["IdePage (numkit_ide) / Консоль m> / SettingsPage"]
    APP["Ring-3 сервис: /data/apps/qwen_agent.app"]
    PLAN["Heterogeneous Execution Planner (Auto / CPU / GPU / Hybrid / Custom)"]
    CPU_W["CPU WorkerPool (N-1 потоков, 2 MiB HugePages, Highway AVX2/AVX-512/NEON)"]
    SYS["Ring-3 Syscall ABI (Threads, Futex, HugePages, FsPread, GpuCompute*)"]
    HAL["Ring-0 GpuComputeHal (gpu_compute_hal.h)"]
    IR["KeelGpuIr (GpuShaderStage::Compute) + NativeIsa Fast-Path"]
    AMD["amd_compute.drv (GMC/VMHUB + MEC Compute + SDMA Copy)"]
    NV["nvidia_compute.drv (GSP-RM + MMU + Compute GPFIFO + Copy Engine)"]
    INT["IntelGpuDevice (PPGTT48 + RCS0/CCS Compute + BCS0 Copy)"]

    UI <-->|"keel::ipc + Shm"| APP
    APP --> PLAN
    PLAN --> CPU_W
    PLAN --> SYS
    SYS --> HAL
    HAL --> IR
    HAL --> AMD
    HAL --> NV
    HAL --> INT
```

---

## 2. Обязательные требования ИИ-движка к GPU-драйверам (Чек-лист для агента драйверов)

Чтобы гетерогенный планировщик нагрузки работал без простоев PCIe и микрофризов графической оболочки `Command Deck`, каждый вычислительный драйвер GPU **обязан** реализовать следующие возможности:

### 2.1. Безопасное сосуществование с активным `DisplayDriver` (60 FPS UI QoS)
* **Никакого сброса скан-аута:** инициализация Compute-очередей не должна разрушать активный пайплайн вывода экрана в [amd_display.h](../../drivers/include/cmdeck/drivers/amd_display.h), [nvidia_display.h](../../drivers/include/cmdeck/drivers/nvidia_display.h) и [intel_gpu.h](../../drivers/include/cmdeck/drivers/intel_gpu.h).
* **Жёсткая изоляция VRAM дисплея:** физические диапазоны скан-аут буферов (`kMaxScanouts`), аппаратного курсора и резерва композитора/GLES3 (`~256..512 МиБ`) исключаются из пула аллокатора `GpuComputeHal` на уровне менеджера памяти драйвера.
* **Квантование времени батчей:** один `submit` в `Compute Queue` не должен монополизировать GPU дольше `~5..10 мс` без возможности переключения контекста, чтобы UI на `TTY2` не терял кадры.
* **Фаза загрузки `priority >= 50`:** так как прошивки (`MEC`/`SDMA` для AMD, `GSP-RM` для NVIDIA, `GuC` для Intel) лежат на разделе `/data/firmware/...`, compute-драйверы регистрируются во второй фазе `DeviceManager` (после монтирования `/data`) и читают блобы через `CmdeckKernelApi::vfs_read_file_alloc`.

### 2.2. Две независимые аппаратные очереди (`Compute` + `Async DMA Transfer`)
Для перекрытия вычислений и пересылки данных по PCIe драйвер обязан поднимать **минимум две параллельные аппаратные очереди**:
1. **`GpuQueueKind::Compute`** — исполнение тензорных шейдеров/ядер.
2. **`GpuQueueKind::Transfer`** — асинхронный аппаратный DMA-движок копирования (`SysMem <-> VRAM`, `VRAM <-> VRAM`, `VRAM Fill/Zero`), работающий **одновременно** с шейдерными ядрами без участия АЛУ GPU и ядер CPU:
   * Обеспечивает **Double-Buffered Prefill Weight Streaming** (на картах с 4–6 ГБ VRAM промпт в 8k–16k токенов для 18-гигабайтной модели считается на 100% скорости GPU за счёт фоновой подкачки слоя `L+1` во время счёта слоя `L`).

### 2.3. 64-битные Timeline Fences в памяти (Zero-Polling Sync)
Никакого блокирующего ожидания через MMIO-регистры на каждый слой трансформера:
* Каждая очередь атомарно записывает монотонно растущее 64-битное значение `u64 seq_no` по указанному `gpu_va` (отображённому на когерентную страницу DMA в системной памяти) по завершении пакета (`End-Of-Pipe` / `ReleaseSemaphore`).
* **Ожидание `GPU -> GPU`:** пакет в очереди `Compute` аппаратно ждёт достижения `fence >= N` от очереди `Transfer` (и наоборот) прямо в командном кольце GPU без возврата управления на CPU.
* **Ожидание `GPU -> CPU`:** короткий spin-wait в Ring-3 по указателю в shared-странице (`< 15 мкс`), а для длинных `Prefill`-батчей — засыпание потока на `WaitQueue` / `Futex`, пробуждаемое прерыванием завершения батча (EOP IRQ).

### 2.4. Иерархия памяти: `2 MiB GPU Huge Pages`, `Pinned System DMA` и `PCIe ReBAR`
Для работы с весами от 2.5 ГБ до 24+ ГБ управление памятью GPU должно поддерживать три механизма:
1. **Виртуальная память GPU с поддержкой 2 MiB страниц (Big/Huge PTEs):**
   * Выделение VRAM под тензоры весов и `Paged KV-Cache` гранулами по **2 МиБ** (с фоллбэком на 64 КиБ / 4 КиБ). На моделях 6–24 ГБ это устраняет промахи внутреннего GPU TLB (`UTLB`) и ускоряет `GEMV` на 10–20%.
   * Точный счётчик `usable_vram_bytes` / `free_vram_bytes` в реальном времени (необходим для `Strict GPU Only` pre-flight проверки и эластичного вытеснения страниц `Paged KV-Cache`).
2. **Импорт закреплённых страниц ОЗУ (`import_host_shm` / Zero-Copy GART):**
   * Маппинг физических страниц Ring-3 `ShmObject` (включая 2 МиБ страницы) напрямую в адресное пространство GPU (`GPU VA`) с флагом кэш-когерентного PCIe Snoop:
     * На встроенной графике (**UMA**: Intel Xe, AMD Ryzen APU) даёт **100% Zero-Copy** доступ к весам модели в системной RAM без копирования.
     * На дискретных картах (**dGPU**: NVIDIA, AMD Radeon) даёт полную скорость PCIe DMA (`12–26 ГБ/с`) из памяти процесса `qwen_agent.app` напрямую в VRAM без промежуточных буферов ядра.
3. **Поддержка PCIe Resizable BAR (`ReBAR`) в ядре ([pcie.cpp](../../kernel/src/bus/pcie.cpp)):**
   * Доработать перечисление PCIe для чтения и активации `PCIe Extended Capability 0x0015 (Resizable BAR)` перед `allocate_bar` (при поддержке 64-битного окна платформой).
   * Если `ReBAR` активен (`cpu_visible_bar_bytes == total_vram_bytes`), драйвер отдаёт Write-Combining окно (`map_wc`), позволяя пересылать мелкие векторы активаций (`8–32 КиБ` при параллельном счёте `CPU || GPU` на фазе `Decode`) за `< 2 мкс` прямым SIMD-копированием. Если `ReBAR` недоступен (окно 256 МиБ) — драйвер прозрачно использует `Transfer Queue`.

### 2.5. Вычислительные примитивы: двухслойная модель (`KeelGpuIr::Compute` + точечный `NativeIsa`)
* **`KeelGpuIr::Compute` — обязательный 100% переносимый базовый слой** ([gpu_ir.h](../../kernel/include/cmdeck/kernel/gpu_ir.h)):
  * Размеры рабочей группы `workgroup_size[3]` и встроенные регистры: `LoadGlobalId`, `LoadLocalId`, `LoadWorkgroupId`, `LoadSubgroupLaneId`, `LoadSubgroupSize`.
  * Чтение/запись буферов (`SSBO`): `BufferLoadU32`, `BufferLoadU32x4` (128-битная векторная загрузка блока квантования за 1 транзакцию), `BufferStoreU32`, `BufferAtomicAddU32`.
  * Инструкции деквантования и скалярного произведения: `UnpackF16x2` / `PackF16x2` и **`IDot4S8` (`dp4a`: `int8x4 · int8x4 + int32 -> int32`)** — обеспечивает `75..85%` пиковой пропускной способности GDDR6 на фазе `Decode` без привязки к Tensor Cores.
  * Разделяемая память `SharedMemory` (`32..64 КиБ` `LDS`/`SLM`/`Shared`) + `WorkgroupBarrier` + внутриварповые редукции (`SubgroupAddF32`, `SubgroupMaxF32`, `SubgroupShuffleXor`).
* **`ComputeProgramFormat::NativeIsa` — точечный турбо-ускоритель для 3–4 горячих матричных ядер (`GEMM` / `FlashAttention`):**
  * Позволяет драйверу исполнять специализированные микро-ядра под аппаратные матричные блоки (**NVIDIA Tensor Cores `HMMA/IMMA`**, **AMD `WMMA`**, **Intel `DPAS`**), ускоряя фазу `Prefill` и батчевую спекулятивную верификацию в **4–8 раз** без усложнения общего `KeelGpuIr`.
  * При инициализации драйвер за ~2 мс сверяет выход `NativeIsa`-ядра на матрице `64x64` с эталоном `KeelGpuIr::Compute` и при отсутствии аппаратной поддержки на старом чипе автоматически откатывается на `KeelGpuIr::Compute`.

### 2.6. Паспорт возможностей устройства (`GpuComputeCaps`)

```cpp
struct GpuComputeCaps {
    GpuBackendKind backend = GpuBackendKind::None;
    u16 pci_vendor_id = 0u;
    u16 pci_device_id = 0u;
    u32 arch_code = 0u;              // Напр. sm_75/86/89, gfx1030/1100, gen12

    bool is_uma_shared_ram = false;  // true для iGPU (Zero-Copy Shm), false для dGPU
    bool has_async_transfer = false; // Наличие независимой SDMA / Copy Engine / BCS0
    bool has_rebar_full = false;     // Весь VRAM виден напрямую в CPU WC BAR
    bool has_fp16_alu = false;
    bool has_int8_dp4a = false;      // Аппаратный dot4(i8x4, i8x4)
    bool has_matrix_cores = false;   // Tensor Cores / WMMA / XMX
    bool supports_2m_pages = false;
    bool supports_native_isa = false;

    u64 total_vram_bytes = 0u;       // Полный физический VRAM (или лимит UMA)
    u64 reserved_display_bytes = 0u; // Занято DisplayDriver + резерв оболочки
    u64 usable_vram_bytes = 0u;      // Реально доступно под веса и KV-Cache
    u64 cpu_visible_bar_bytes = 0u;  // Размер WC-окна BAR

    u32 compute_units = 0u;          // SM / CU / WGP / EU Subslices
    u32 subgroup_size = 32u;         // 32 (NV / RDNA wave32), 64 (GCN), 16 (Intel)
    u32 max_workgroup_threads = 1024u;
    u32 max_shared_mem_bytes = 49152u;
};
```

### 2.7. Пакетная отправка команд из Ring-3 (`Command Batching`)
`GpuComputeHal` и сисколл отправки принимают **массив команд (`ArrayRef<GpuComputeCmd>`) за один вызов**: все запуски ядер слоя/модели, барьеры, копирования и ожидание/сигнал `TimelineFence` сериализуются драйвером в один сегмент командного кольца с одним ударом в `Doorbell`.

### 2.8. Пять жёстких системных инвариантов чистоты и безопасности в ядре `cmdeck`
1. **Никаких C++ `vtable` через границу загружаемых `*.drv` — только POD-таблица с `CMDECK_ABI`:**
   * На `x86_64` `BOOTX64.EFI` использует `ms_abi`, а ELF64 `*.drv` — `sysv_abi`. Бинарный контракт драйвера оформляется строго как POD-структура указателей на функции `struct CmdeckGpuComputeOps` с атрибутом `CMDECK_ABI` и полями `abi_version` / `struct_size` (по образцу `CmdeckKernelApi` в [driver_abi.h](../../kernel/include/cmdeck/abi/driver_abi.h)).
2. **Единый владелец физического PCI-устройства (`Display` + `Compute` без борьбы за `BAR0`):**
   * Базовый драйвер карты (`AmdDisplayDevice`, `NvidiaDisplayDevice`, `IntelGpuDevice`) экспортирует дескриптор общего ядра устройства (`GpuDeviceSharedCore`: синхронизация регистров, карта зарезервированных регионов VRAM дисплея, `BAR0`/`BAR1` маппинги, IRQ) через `register_service` / `DeviceManager`. Подгружаемый `*_compute.drv` подключается к этому ядру, а не переинициализирует PCI BAR поверх живого дисплея.
3. **Защита от DMA Use-After-Free и TDR-восстановление при завершении Ring-3 процесса:**
   * Контекст вычислений в [process.cpp](../../kernel/src/kernel/process.cpp) представлен дескриптором `HandleKind::GpuContext`, а импортированные страницы `ShmObject` удерживают `dma_pin_count`.
   * При завершении/`kill` процесса деструктор `GpuContext` строго по порядку: **(а)** дожидается завершения очередей контекста или делает аппаратный preempt/reset очереди по TDR-таймауту (`~2..5 с`) без падения экрана и ядра, **(б)** очищает GPU PTE и сбрасывает GPU TLB, **(в)** снимает `dma_pin_count` и освобождает физические страницы.
4. **Строгие барьеры памяти перед ударом в `Doorbell` (`WC` и Non-Coherent DMA):**
   * Любая запись CPU в Write-Combining окно `ReBAR` или командное кольцо обязана завершаться `dma_wmb()` (`sfence` на `x86_64`, `dsb ishst` на `aarch64`, см. [dma.h](../../kernel/include/cmdeck/kernel/dma.h)) перед записью в MMIO `Doorbell`.
5. **Нейтральность `GpuComputeHal` к предметной области:**
   * Драйверный слой не содержит хардкода под конкретную LLM — тот же самый `GpuComputeHal` доступен для GPU-ускорения матричных и DSP-вычислений самого **`numkit` / `m_lang`**.

---

## 3. Специфика реализации драйверов по вендорам (`AMD`, `NVIDIA`, `Intel`)

### 3.1. Драйвер `AMD Compute` (вокруг [amd_display.h](../../drivers/include/cmdeck/drivers/amd_display.h) и [amd_ip_discovery.cpp](../../drivers/src/video/amd/amd_ip_discovery.cpp))
* **Архитектуры:** GCN 4/5 (Polaris, Vega) и RDNA 1 / 2 / 3 / 3.5 (`gfx1010`..`gfx1150`).
* **Память (`GMC` + `VMHUB`):** определение полного VRAM (`CONFIG_MEMSIZE`), `GART` (VMID 0) и 4-уровневые таблицы страниц `VMID 1..15` с поддержкой `2 MiB` PDE-страниц для VRAM и `System/Snooped` PTE для импортированных `ShmObject`.
* **Микрокод (`/data/firmware/amdgpu/`):** загрузка `*_mec.bin` и `*_sdma.bin` (+ снятие clock/power-gating через `RLC`/`SMU`/`PSP` при необходимости).
* **Очереди:** `MEC` (`HQD` + `PM4`: `PACKET3_DISPATCH_DIRECT`, `PACKET3_ACQUIRE_MEM`, `PACKET3_RELEASE_MEM` 64-bit EOP fence) + `SDMA0` (`SDMA_OP_COPY`, `SDMA_OP_POLL_REGMEM`, `SDMA_OP_FENCE`).
* **Кодогенерация:** `KeelGpuIr::Compute -> RDNA (wave32) / GCN (wave64)` (`GLOBAL_LOAD_DWORDX4`, `LDS`, `V_DOT4_I32_I8`, `DPP` редукции) + `NativeIsa` (`WMMA` на RDNA3+).

### 3.2. Драйвер `NVIDIA Compute` (вокруг [nvidia_display.h](../../drivers/include/cmdeck/drivers/nvidia_display.h) и [nvidia_chip.cpp](../../drivers/src/video/nvidia/nvidia_chip.cpp))
* **Архитектуры:** Turing (`TU10x/TU11x`), Ampere (`GA10x`), Ada Lovelace (`AD10x`).
* **Инициализация `GSP-RM` (`/data/firmware/nvidia/<chip>/`):** загрузка прошивки RISC-V сопроцессора GSP по открытому RPC-протоколу (`open-gpu-kernel-modules`) с бесшовной координацией активного скан-аута `NvidiaDisplayDevice`.
* **Память (`GV100+ MMU`):** 49-битные таблицы страниц `PDB -> PML4 -> ...` с `2 MiB` Big Pages (`VidMem` и `SysMemCoh`).
* **Очереди (`GPFIFO` + `Usermode Doorbell`):** `Compute Channel` (`0xC5C0` / `0xC7C0` / `0xC9C0`, запуск через **QMD** + 64-bit `Release` семафор) + `Async Copy Channel` (`0xC5B5` / `0xC7B5`, `LAUNCH_DMA` + 64-bit семафор).
* **Кодогенерация:** `NativeIsa` (`SASS` микро-ядра с `IMMA`/`HMMA` Tensor Cores и `__dp4a`) + базовый транслятор `KeelGpuIr::Compute`.

### 3.3. Доработка `Intel Xe Compute` ([intel_gpu.h](../../drivers/include/cmdeck/drivers/intel_gpu.h))
* Поверх уже готовых `IntelPpgtt48`, `m_rcs0`, `m_bcs0` и `compile_intel_eu_shader` добавляются пакеты `GPGPU_WALKER` / `COMPUTE_WALKER` + `SLM` в `m_rcs0` и `XY_FAST_COPY_BLT` / `MI_COPY_MEM_MEM` + `MI_FLUSH_DW` 64-bit fence в `m_bcs0`.
* На системах `dGPU + Intel iGPU` оба устройства регистрируются в `GpuComputeHal` одновременно.

---

## 4. Гетерогенный планировщик нагрузки и пользовательские режимы (`ComputePolicy`)

### 4.1. Принципы распределения ресурсов (`40 мс Micro-Probe` + `CPU || GPU Overlap`)
1. **Приоритет размещения в VRAM (по полезности каждого байта):**
   * **№1:** `Paged KV-Cache` (`Q8_0`, страницы по 256 токенов) + проекции `Attention (Wq, Wk, Wv, Wo)` + `LM_Head`.
   * **№2:** Плотные слои `SwiGLU FFN` (для Dense-моделей) или `Frequency-LRU` кэш самых частых «кодерских» экспертов (для MoE `Qwen3-Coder-30B-A3B`).
   * **№3:** `Token Embeddings` (~0.5–0.7 ГБ, 1 строка на токен) переезжают в VRAM только при полном избытке видеопамяти (`12–16+ ГБ`).
2. **Три механизма параллельной работы без простоев:**
   * **Double-Buffered DMA Streaming на `Prefill`:** когда модель не влезает в VRAM (4–8 ГБ), `Transfer Queue` подкачивает слой `L+1` параллельно со счётом слоя `L` на `Compute Queue`.
   * **Внутрислойное расщепление (`Intra-Layer Concurrent Split`) на `Decode`:** GPU и пул потоков CPU считают свои доли экспертов/тензоров **одновременно**, обмениваясь только вектором активаций (`8–16 КиБ`).
   * **Спекулятивное декодирование (`Draft-on-GPU + Batched Verify`):** при наличии свободных `~0.6–1.0 ГБ VRAM` сверхбыстрая `Qwen3-0.6B` генерирует пачки по `6..8` токенов кода (и обслуживает `< 25 мс` FIM-автокомплит в `IdePage`), а основная модель проверяет все 8 токенов за один мини-`GEMM` проход.
3. **Кооперация с `numkit` и эластичность:** при вызове агентом `m_eval` потоки инференса засыпают на `FutexWait`, уступая 100% CPU и очередей GPU расчётам `m_lang`; при росте контекста `Paged KV-Cache` эластично вытесняет кэшируемые слои из VRAM в RAM без OOM.

### 4.2. Пользовательские режимы вычислений (`SettingsPage`, `IdePage`, консоль `m>`)
* **`Auto (Smart Hybrid)`** *(по умолчанию)* — автокалибровка + оптимальный гибрид с резервом памяти и 1–2 ядер CPU под UI и `numkit`.
* **`CPU Only`** — `0 МБ VRAM`, работает только пул потоков CPU (`Highway AVX2 / AVX-512 / NEON`). Эталон точности, экономия батареи ноутбука.
* **`GPU Only (Strict VRAM)`** — 100% весов и KV-кэша строго в VRAM выбранного GPU; ядра CPU и системная шина RAM на 100% свободны для `numkit`. Включает честную **pre-flight проверку** бюджета памяти до старта.
* **`Hybrid: VRAM Max + CPU Spillover`** — максимальное заполнение VRAM + DMA-стриминг на `Prefill` + параллельный досчёт хвоста на CPU.
* **`Hybrid: MoE Balanced (Attention GPU / Experts CPU)`** — экономичный профиль под `Qwen3-Coder-30B-A3B` на картах 4–8 ГБ VRAM (`~3 ГБ VRAM` под Attention/KV, эксперты в RAM).
* **`Custom (Manual)`** — ручной выбор GPU (`GPU #0`, `GPU #1`, `Multi-GPU`), потолков `Max VRAM / Max RAM`, числа потоков CPU, длины контекста (`4k..64k`), формата KV (`FP16`/`Q8_0`) и `Speculative Draft`.

### 4.3. Сводная матрица профилей оборудования

| GPU VRAM | CPU RAM | Оптимальная связка | Схема работы в `Auto` |
| :--- | :--- | :--- | :--- |
| **4 ГБ** | 16 ГБ | `Qwen3-8B` (`Q4_K_M`, ~4.9 ГБ) | ~3.2 ГБ (Attention + `LM_Head` + часть FFN) в VRAM, ~1.7 ГБ в RAM; GPU DMA-стриминг на Prefill. |
| **4 ГБ** | 32+ ГБ | `Qwen3-Coder-30B-A3B` (~17.5 ГБ) | **100% Attention + KV-Cache + `LM_Head`** (~3.1 ГБ) в VRAM; MoE-эксперты в RAM (~1.2 ГБ чтений/токен). |
| **6–8 ГБ** | 16–32 ГБ | `Qwen3-8B` *(или `30B-A3B` при 32 ГБ)* | `Qwen3-8B` **на 100% в VRAM** (`GPU Only` скорость, CPU свободен). Для `30B-A3B` — Attention + Frequency-LRU топ-экспертов в VRAM + параллельный счёт `GPU \|\| CPU`. |
| **12 ГБ** | 32+ ГБ | `Qwen3-14B` (~8.5 ГБ) **+ `0.6B` Draft** *(или `30B-A3B`)* | `14B + 0.6B Draft + 32k KV` **на 100% в VRAM**; либо `30B-A3B` (~60% экспертов + Draft в VRAM, верификация пачками по 8 токенов). |
| **16–24+ ГБ** | 32–64+ ГБ | `Qwen3-Coder-30B-A3B` / `Qwen3-32B` **+ `0.6B/1.7B` Draft** | На 20–24 ГБ **вся 30B/32B модель + Draft + 64k KV на 100% в VRAM**; на 16 ГБ — 90% в VRAM, хвост в iGPU UMA / DDR5. |

---

## 5. Доработки ядра и `cmdeck/sdk` для многопоточного Ring-3

В [syscall_abi.h](../../kernel/include/cmdeck/abi/syscall_abi.h), [process.cpp](../../kernel/src/kernel/process.cpp) и `cmdeck/sdk` добавляются:

| Подсистема | Что добавляем | Назначение |
| :--- | :--- | :--- |
| **Ring-3 Потоки + TLS** | `ThreadSpawn`, `ThreadExit`, `ThreadJoin`, `ThreadSetAffinity`, `ThreadSetPriority` + `FS_BASE` / `TPIDR_EL0` | Многопоточный `WorkerPool` для любых `*.app` (`qwen_agent.app`), изоляция ядер под плавный GUI. |
| **Синхронизация** | `FutexWait`, `FutexWake` (поверх `bare_futex_*` в [sched.h](../../kernel/include/cmdeck/kernel/sched.h)) | Низколатентные барьеры между слоями и уступка CPU во время `m_eval`. |
| **Память (Huge Pages)** | Флаг `kSysVmHuge2M` в `VmAlloc` / `ShmMap`, снятие лимита `kMaxShmPagesPerMap = 4096` (16 МиБ) | Размещение моделей 5–32 ГБ без промахов CPU TLB и zero-copy импорт в GPU. |
| **Быстрый файловый I/O** | `FsPread(fd, offset, buf, len)` блоками по 2–4 МиБ (вместо 4 КиБ bounce) | Быстрая загрузка `.gguf` с `/data/models/` (NVMe / exFAT). |
| **SIMD контекст** | Расширение `XSAVE` в [gdt_idt.cpp](../../kernel/src/arch/x86_64/gdt_idt.cpp) под `AVX-512` (`XCR0[5..7]`), мультитаргет Highway в `keel::llm` | Пиковая производительность CPU (`SSE4.2 -> AVX2+FMA -> AVX-512 VNNI`, `ARM NEON DotProd`). |
| **PCIe шина** | Активация `Resizable BAR` (`Ext Cap 0x0015`) в [pcie.cpp](../../kernel/src/bus/pcie.cpp) | Прямой WC-доступ CPU ко всему объёму VRAM (4..24+ ГБ). |
| **GPU Compute Syscalls** | `GpuEnum`, `GpuBufferOp`, `GpuProgramCreate`, `GpuSubmitBatch`, `GpuFenceWait` | Безопасный дескрипторный доступ из Ring-3 к одному или нескольким GPU. |

---

## 6. Этапы реализации и критерии приёмки драйвера («AI-Ready Gate»)

### Порядок этапов
1. **Этап 1:** Контракт `gpu_compute_hal.h` + `KeelGpuIr::Compute` + хостовый/софтварный бэкенд и многопоточный Ring-3 (`Threads`, `Futex`, `2M HugePages`, `FsPread`) в ядре и `cmdeck/sdk`.
2. **Этап 2:** PCIe `ReBAR` + доводка `Intel Xe Compute` (первый железный бэкенд на базе готовых `PPGTT48`, `RCS0`, `BCS0`, `intel_eu_codegen`) + базовый движок `keel::llm` с поддержкой всех режимов `ComputePolicy`.
3. **Этап 3:** Вычислительный драйвер `AMD` (`GMC/VMHUB` + `MEC` + `SDMA` + `RDNA/GCN Compute`).
4. **Этап 4:** Вычислительный драйвер `NVIDIA` (`GSP-RM` + `MMU` + `Compute QMD` + `Copy Engine`).
5. **Этап 5:** Интеграция ИИ-агента `qwen_agent.app` с инструментами `numkit::Engine`, `SettingsPage`, `IdePage` и консолью `m>`.

### Пять приёмочных тестов («AI-Ready Gate») для каждого GPU-драйвера
Драйвер `AMD`, `NVIDIA` или `Intel` считается готовым под встроенный ИИ после прохождения 5 тестов при активном экране `TTY2`:
1. **`Test 1 — Caps & VRAM Accounting`:** точное определение `total_vram_bytes` и `usable_vram_bytes` (скан-аут защищён), аллокация/освобождение `2 MiB` блоков до 95% бюджета без утечек.
2. **`Test 2 — Async DMA & Overlap`:** копирование 256 МиБ `Pinned Shm <-> VRAM` через `Transfer Queue` (`SDMA`/`CE`) с проверкой `CRC32` параллельно со счётом на `Compute Queue` по 64-битному `TimelineFence` без участия CPU.
3. **`Test 3 — Basic Compute & Subgroup Reduction`:** ядро `RMSNorm + RoPE` на `SharedMemory` и внутриварповых редукциях сходится с эталоном `Highway CPU` (`max_abs_err < 1e-5`).
4. **`Test 4 — Quantized Tensor Kernels (`Q4_K_M` & `Q8_0`)`:** умножение `[4096 x 4096]` в режимах `Decode (batch=1)` и `Prefill (batch=512)` сходится с `Highway CPU` (`max_abs_err < 1e-3`) и достигает **`>= 65..75%` паспортной пропускной способности VRAM** на `GEMV`.
5. **`Test 5 — Coexistence & TDR Stress`:** 60 секунд непрерывной нагрузки `Compute + Async DMA` (пачками по ~5 мс) + тест аварийного убийства Ring-3 процесса-клиента при активном UI `Command Deck` на `TTY2` — без артефактов экрана, зависаний курсора и утечек страниц DMA.
