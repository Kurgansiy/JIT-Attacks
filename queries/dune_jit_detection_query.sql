-- Hook-Based Defense Against JIT Liquidity Attacks
-- Historical JIT candidate extraction for Uniswap v3 on Ethereum
--
-- Expected output:
-- pool, provider, mint/swap/burn timing, size ratios, estimated fees, JIT label proxy
--
-- How to use in Dune:
-- 1. Create a new query
-- 2. Paste this SQL
-- 3. Adjust values inside params if needed
-- 4. Run and share the resulting query_id

WITH
params AS (
    SELECT
        CAST(30 AS INTEGER) AS lookback_days,
        CAST(100000 AS DOUBLE) AS min_swap_usd,
        CAST(60 AS INTEGER) AS max_minutes_mint_to_swap,
        CAST(20 AS INTEGER) AS max_minutes_swap_to_burn,
        CAST(0.40 AS DOUBLE) AS min_liquidity_to_swap_ratio,
        CAST(0.0030 AS DOUBLE) AS assumed_fee_tier
),

raw_mints AS (
    SELECT
        contract_address AS pool,
        owner AS provider,
        evt_block_time AS mint_time,
        evt_block_number AS mint_block,
        evt_tx_hash AS mint_tx_hash,
        evt_index AS mint_evt_index,
        tickLower AS tick_lower,
        tickUpper AS tick_upper,
        CAST(amount AS DOUBLE) AS minted_liquidity,
        CAST(amount0 AS DOUBLE) AS minted_amount0,
        CAST(amount1 AS DOUBLE) AS minted_amount1
    FROM uniswap_v3_ethereum.Pair_evt_Mint
    WHERE evt_block_time >= NOW() - INTERVAL '30' DAY
),

raw_burns AS (
    SELECT
        contract_address AS pool,
        owner AS provider,
        evt_block_time AS burn_time,
        evt_block_number AS burn_block,
        evt_tx_hash AS burn_tx_hash,
        evt_index AS burn_evt_index,
        tickLower AS tick_lower,
        tickUpper AS tick_upper,
        CAST(amount AS DOUBLE) AS burned_liquidity,
        CAST(amount0 AS DOUBLE) AS burned_amount0,
        CAST(amount1 AS DOUBLE) AS burned_amount1
    FROM uniswap_v3_ethereum.Pair_evt_Burn
    WHERE evt_block_time >= NOW() - INTERVAL '30' DAY
),

raw_swaps AS (
    SELECT
        dt.tx_hash AS swap_tx_hash,
        dt.block_time AS swap_time,
        dt.block_number AS swap_block,
        dt.project_contract_address AS pool,
        dt.tx_from AS swapper,
        dt.amount_usd AS swap_usd,
        dt.token_pair,
        dt.token_sold_symbol,
        dt.token_bought_symbol
    FROM dex.trades dt
    CROSS JOIN params p
    WHERE dt.blockchain = 'ethereum'
      AND dt.project = 'uniswap'
      AND dt.project_version = '3'
      AND dt.block_time >= NOW() - INTERVAL '30' DAY
      AND dt.amount_usd >= p.min_swap_usd
),

mint_swap_pairs AS (
    SELECT
        m.pool,
        m.provider,
        m.mint_time,
        m.mint_block,
        m.mint_tx_hash,
        m.mint_evt_index,
        m.tick_lower,
        m.tick_upper,
        m.minted_liquidity,
        m.minted_amount0,
        m.minted_amount1,
        s.swap_time,
        s.swap_block,
        s.swap_tx_hash,
        s.swapper,
        s.swap_usd,
        s.token_pair,
        s.token_sold_symbol,
        s.token_bought_symbol,
        date_diff('minute', m.mint_time, s.swap_time) AS minutes_mint_to_swap,
        row_number() OVER (
            PARTITION BY m.pool, m.provider, m.mint_tx_hash, m.mint_evt_index
            ORDER BY s.swap_time ASC, s.swap_tx_hash ASC
        ) AS swap_rank
    FROM raw_mints m
    JOIN raw_swaps s
      ON s.pool = m.pool
     AND s.swap_time >= m.mint_time
    CROSS JOIN params p
    WHERE s.swap_time <= m.mint_time + INTERVAL '60' MINUTE
),

first_swap_after_mint AS (
    SELECT *
    FROM mint_swap_pairs
    WHERE swap_rank = 1
),

mint_swap_burn AS (
    SELECT
        ms.pool,
        ms.provider,
        ms.mint_time,
        ms.mint_block,
        ms.mint_tx_hash,
        ms.tick_lower,
        ms.tick_upper,
        ms.minted_liquidity,
        ms.minted_amount0,
        ms.minted_amount1,
        ms.swap_time,
        ms.swap_block,
        ms.swap_tx_hash,
        ms.swapper,
        ms.swap_usd,
        ms.token_pair,
        ms.token_sold_symbol,
        ms.token_bought_symbol,
        ms.minutes_mint_to_swap,
        b.burn_time,
        b.burn_block,
        b.burn_tx_hash,
        b.burned_liquidity,
        b.burned_amount0,
        b.burned_amount1,
        date_diff('minute', ms.swap_time, b.burn_time) AS minutes_swap_to_burn,
        row_number() OVER (
            PARTITION BY ms.pool, ms.provider, ms.mint_tx_hash
            ORDER BY b.burn_time ASC, b.burn_tx_hash ASC
        ) AS burn_rank
    FROM first_swap_after_mint ms
    JOIN raw_burns b
      ON b.pool = ms.pool
     AND b.provider = ms.provider
     AND b.tick_lower = ms.tick_lower
     AND b.tick_upper = ms.tick_upper
     AND b.burn_time >= ms.swap_time
    CROSS JOIN params p
    WHERE b.burn_time <= ms.swap_time + INTERVAL '20' MINUTE
),

first_burn_after_swap AS (
    SELECT *
    FROM mint_swap_burn
    WHERE burn_rank = 1
),

scored AS (
    SELECT
        pool,
        provider,
        mint_time,
        mint_block,
        mint_tx_hash,
        swap_time,
        swap_block,
        swap_tx_hash,
        burn_time,
        burn_block,
        burn_tx_hash,
        tick_lower,
        tick_upper,
        minted_liquidity,
        burned_liquidity,
        swap_usd,
        token_pair,
        token_sold_symbol,
        token_bought_symbol,
        minutes_mint_to_swap,
        minutes_swap_to_burn,
        CASE
            WHEN swap_usd = 0 THEN NULL
            ELSE minted_liquidity / swap_usd
        END AS liquidity_to_swap_ratio,
        swap_usd * 0.0030 AS estimated_swap_fees_usd,
        CASE
            WHEN minutes_mint_to_swap <= 60
             AND minutes_swap_to_burn <= 20
             AND swap_usd >= 100000
             AND minted_liquidity / NULLIF(swap_usd, 0) >= 0.40
            THEN TRUE
            ELSE FALSE
        END AS is_likely_jit_attack,
        CASE
            WHEN minutes_mint_to_swap <= 5
             AND minutes_swap_to_burn <= 5
             AND swap_usd >= 500000
             AND minted_liquidity / NULLIF(swap_usd, 0) >= 0.75
            THEN 'HIGH'
            WHEN minutes_mint_to_swap <= 15
             AND minutes_swap_to_burn <= 10
             AND swap_usd >= 250000
             AND minted_liquidity / NULLIF(swap_usd, 0) >= 0.50
            THEN 'MEDIUM'
            ELSE 'LOW'
        END AS jit_risk_score
    FROM first_burn_after_swap
)

SELECT
    pool,
    provider,
    mint_time,
    mint_block,
    mint_tx_hash,
    swap_time,
    swap_block,
    swap_tx_hash,
    burn_time,
    burn_block,
    burn_tx_hash,
    tick_lower,
    tick_upper,
    minted_liquidity,
    burned_liquidity,
    swap_usd,
    token_pair,
    token_sold_symbol,
    token_bought_symbol,
    minutes_mint_to_swap,
    minutes_swap_to_burn,
    liquidity_to_swap_ratio,
    estimated_swap_fees_usd,
    jit_risk_score,
    is_likely_jit_attack
FROM scored
ORDER BY swap_time DESC
