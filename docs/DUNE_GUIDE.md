# Dune Analytics - JIT Attack Data Collection Guide

## 📊 Использование Dune Analytics для симуляций

Этот гайд объясняет, как использовать SQL запросы для сбора данных JIT атак из Uniswap V3.

---

## 🚀 Быстрый старт

### 1. Создать учёт на Dune Analytics
- Перейти на [dune.com](https://dune.com)
- Зарегистрироваться или войти
- Перейти в "New Query"

### 2. Выбрать датасет
```
Database: ethereum
Namespace: uniswap_v3_ethereum
```

### 3. Запустить детектор JIT атак
Используйте запрос из файла:

- `queries/dune_jit_detection_query.sql`

---

## 📋 Прямое обнаружение JIT (Рекомендуется)

**Файл**: `queries/dune_jit_detection_query.sql`

**Что делает:**
- Находит ликвидность, добавленную непосредственно перед большой сделкой
- Вычисляет отношение размеров
- Оценивает риск JIT на основе временного окна
- Рассчитывает примерную прибыль атакующего

**Шаги:**

1. Откройте новый запрос на Dune
2. Скопируйте содержимое `queries/dune_jit_detection_query.sql`
3. Запустите (Ctrl+Enter)
4. Сохраните query и пришлите `query_id`
5. Либо экспортируйте CSV вручную, либо используйте API-скрипт:

```bash
export DUNE_API_KEY=YOUR_API_KEY
python3 scripts/fetch_dune_data.py --query-id YOUR_QUERY_ID
```

**Параметры для настройки** (в самом SQL):
```sql
-- Измените эти значения в WHERE clauses:

-- Минимальный размер сделки для анализа
AND s.swap_value_usd > 100000  -- $100K+

-- Максимальное времени между mint и swap
AND s.block_time <= l.block_time + INTERVAL '1 hour'

-- Минимально требуемое отношение ликвидности к размеру сделки
AND l.liquidity_value_usd > s.swap_value_usd * 0.4
```

**Интерпретация результатов:**

| Колонка | Значение |
|---------|----------|
| `jit_risk_score` | HIGH/MEDIUM/LOW - оценка вероятности JIT |
| `minutes_between_mint_and_swap` | Время между добавлением и сделкой |
| `liquidity_to_swap_ratio_pct` | % ликвидности от размера свопа |
| `is_likely_jit_attack` | TRUE если высокая вероятность JIT |
| `estimated_jit_profit_usd` | Примерная прибыль (грубая оценка) |

---

## 📈 Запрос 2: Анализ поведенческих паттернов

**Файл**: `dune_jit_pattern_analysis.sql`

**Что делает:**
- Анализирует активность в пуле
- Выявляет необычные паттерны торговли
- Вычисляет "JIT probability score"
- Не требует данных о ликвидности (безопаснее)

**Используйте когда:**
- Нет полных данных о ликвидности
- Нужен более консервативный подход
- Анализируете поведение в целом

---

## 💾 Экспорт данных

### Способ 1: CSV экспорт (быстро)
1. После запуска нажмите "Export" → "CSV"
2. Откройте в Excel / Google Sheets

### Способ 2: API (программно)
```python
import requests
import pandas as pd

# Используйте scripts/fetch_dune_data.py
# Он делает execute -> poll status -> fetch results
# и сохраняет CSV в data/processed/jit_data.csv

df = pd.read_csv('data/processed/jit_data.csv')
df.to_csv('jit_data.csv', index=False)
```

### Способ 3: SOQL Query (через Dune UI)
```
SELECT * FROM query_XXXXX
WHERE jit_risk_score = 'HIGH'
```

---

## 🔍 Анализ результатов

### Пример 1: Явная JIT атака
```
liquidity_provider: 0x1234...
liquidity_added_time: 2024-01-15 10:30:00
swap_time: 2024-01-15 10:31:30
minutes_between_mint_and_swap: 1.5
liquidity_to_swap_ratio_pct: 45.2
jit_risk_score: HIGH
estimated_jit_profit_usd: 2,450
```
**Интерпретация**: Явная JIT атака - ликвидность добавлена за 1.5 минуты до сделки

### Пример 2: Нормальная ликвидность
```
liquidity_provider: 0x5678...
liquidity_added_time: 2024-01-14 09:00:00
swap_time: 2024-01-15 14:30:00
minutes_between_mint_and_swap: 1410
liquidity_to_swap_ratio_pct: 8.5
jit_risk_score: LOW
```
**Интерпретация**: Нормальный LP - ликвидность добавлена за день до сделки

---

## 📊 Агрегация данных для симуляций

После экспорта CSV, используйте Python для подготовки данных:

```python
import pandas as pd
import numpy as np

# Загрузить данные из Dune
df = pd.read_csv('jit_data.csv')

# Фильтровать только HIGH риск атаки
jit_attacks = df[df['jit_risk_score'] == 'HIGH'].copy()

# Агрегировать по пулам
pool_stats = jit_attacks.groupby('pool_address').agg({
    'is_likely_jit_attack': 'sum',
    'estimated_jit_profit_usd': 'sum',
    'swap_value_usd': 'mean'
}).rename(columns={
    'is_likely_jit_attack': 'total_jit_attacks',
    'estimated_jit_profit_usd': 'total_jit_profit',
    'swap_value_usd': 'avg_swap_size'
})

# Сохранить для симуляций
pool_stats.to_csv('pool_jit_statistics.csv')

# Подготовить исторический датасет
simulation_data = df[[
    'liquidity_added_time',
    'swap_time',
    'liquidity_provider',
    'liquidity_value_usd',
    'swap_value_usd',
    'minutes_between_mint_and_swap',
    'jit_risk_score',
    'is_likely_jit_attack'
]].copy()

simulation_data.to_csv('simulation_dataset.csv', index=False)
print(f"Prepared {len(simulation_data)} records for simulation")
print(f"JIT attacks detected: {simulation_data['is_likely_jit_attack'].sum()}")
```

---

## 🎯 Рекомендуемые параметры

### Для синтезирования отчета
```sql
-- Аналитикам на Dune:
WHERE 
  block_time >= NOW() - INTERVAL '30 days'  -- Последние 30 дней
  AND swap_value_usd > 50000                -- $50K+ свопы
  AND minutes_between_mint_and_swap < 60    -- Меньше часа между mint и swap
```

### Для больших данных
```sql
-- Если запрос слишком длительный:
WHERE 
  block_time >= NOW() - INTERVAL '7 days'   -- Сузить временной диапазон
  AND pool_address IN (                     -- Выбрать конкретные пулы
    SELECT pool 
    FROM uniswap_v3_ethereum.SwapEvent 
    WHERE block_time >= NOW() - INTERVAL '30 days'
    GROUP BY pool
    HAVING COUNT(*) > 1000                  -- Активные пулы
    LIMIT 20
  )
```

---

## 🛠️ Интеграция с проектом

### Структура данных для симуляций

Ожидаемый формат CSV:

```csv
timestamp,blockNumber,liquidityAdded,swapSize,provider,isJitAttack,riskScore
2024-01-15T10:30:00Z,19080000,50000000000000000000,100000000000000000000,0x1234,true,HIGH
2024-01-15T10:31:30Z,19080012,45000000000000000000,98000000000000000000,0x1234,true,HIGH
2024-01-15T14:45:00Z,19081500,10000000000000000000,50000000000000000000,0x5678,false,LOW
```

### Загрузка в проект

```python
# data/process_dune_data.py
import pandas as pd
from pathlib import Path

# Загрузить из Dune
dune_data = pd.read_csv('dune_export.csv')

# Переименовать колонки для нашего формата
dune_data['timestamp'] = pd.to_datetime(dune_data['liquidity_added_time'])
dune_data['liquidityAdded'] = dune_data['liquidity_value_usd'].astype(float)
dune_data['swapSize'] = dune_data['swap_value_usd'].astype(float)
dune_data['provider'] = dune_data['liquidity_provider']
dune_data['isJitAttack'] = dune_data['is_likely_jit_attack'].astype(bool)
dune_data['riskScore'] = dune_data['jit_risk_score']

# Сохранить
output_path = Path('data/processed/simulation_data.csv')
output_path.parent.mkdir(parents=True, exist_ok=True)
dune_data.to_csv(output_path, index=False)

print(f"✅ Processed {len(dune_data)} records")
print(f"   JIT attacks: {dune_data['isJitAttack'].sum()}")
print(f"   Date range: {dune_data['timestamp'].min()} to {dune_data['timestamp'].max()}")
```

---

## ⚠️ Важные замечания

1. **Данные неполные** - Dune может не иметь 100% достоверности
2. **Время задержки** - Данные обновляются с задержкой (1-6 часов)
3. **False positives** - Алгоритм может ложно срабатывать на легитимные действия
4. **Gas оценки** - Приблизительны, требуют уточнения

---

## 🔗 Полезные ссылки

- [Dune Analytics Documentation](https://dune.com/docs/)
- [Uniswap V3 on Dune](https://dune.com/browse/dashboards/uniswap)
- [Solidity Reference](https://docs.soliditylang.org/)
- [Uniswap V3 Docs](https://docs.uniswap.org/contracts/v3/overview)

---

**Документ**: Dune Analytics Integration Guide  
**Версия**: 1.0  
**Дата**: 26.03.2026
