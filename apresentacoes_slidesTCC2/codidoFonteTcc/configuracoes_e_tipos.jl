using Pkg
using CSV
using DataFrames
using JuMP
using Dates
using Graphs
using MathOptInterface
const MOI = MathOptInterface
using HiGHS
using Gurobi
using Metis
using Plots
using ProgressMeter
using BenchmarkTools
using Profile
using SparseArrays

const SOLVER_PADRAO = :gurobi
const GRB_ENV       = Ref{Union{Nothing, Gurobi.Env}}(nothing)

function obter_gurobi_env()
    if GRB_ENV[] === nothing
        GRB_ENV[] = Gurobi.Env()
    end
    return GRB_ENV[]
end

const CAMINHO_VAGAS        = isfile("dados/df_vagas_2023.csv") ? "dados/df_vagas_2023.csv" :
                             isfile("df_vagas_2023.csv")       ? "df_vagas_2023.csv"        : "../dados/df_vagas_2023.csv"
const CAMINHO_CONCORRENCIA = isfile("dados/df_concorrencia_2023.csv") ? "dados/df_concorrencia_2023.csv" :
                             isfile("df_concorrencia_2023.csv")        ? "df_concorrencia_2023.csv"       : "../dados/df_concorrencia_2023.csv"
const K_TOTAL              = 90
const ATIVAR_PPROF         = false

const USAR_PODA = if length(ARGS) > 0
    arg = lowercase(ARGS[1])
    !(arg in ["sem_poda", "false", "0", "no"])
else
    true
end

const LIMITE_ARESTAS_RAM = 85_000
const LIMITE_NNZ_RAM     = 14_000_000

const ORDEM_GLOBAL_SISU = [
    "AC","LB_PPI","LB_PP","LB_I","LB_Q","LB_PCD","LB_EP",
    "LI_PPI","LI_PP","LI_I","LI_Q","LI_PCD","LI_EP",
    "LI_PCD_PPI","LI_PCD_PP","LB_PCD_PPI","LB_PCD_PP",
    "B1","B2"
]
const MOD_TO_INT = Dict{String, Int8}(m => Int8(i) for (i, m) in enumerate(ORDEM_GLOBAL_SISU))
const INT_TO_MOD = Dict{Int8, String}(Int8(i) => m for (i, m) in enumerate(ORDEM_GLOBAL_SISU))
const AC_INT     = MOD_TO_INT["AC"]

const PRIO = fill(Int8(99), length(ORDEM_GLOBAL_SISU), length(ORDEM_GLOBAL_SISU))

const REMANEJAMENTO = Dict(
    "LB_PPI"     => ["LB_PPI","LB_Q","LB_PCD","LB_EP","LI_PPI","LI_Q","LI_PCD","LI_EP","AC"],
    "LB_I"       => ["LB_I","LB_PPI","LB_Q","LB_PCD","LB_EP","LI_PPI","LI_Q","LI_PCD","LI_EP","AC"],
    "LI_PPI"     => ["LI_PPI","LB_PPI","LB_Q","LB_PCD","LB_EP","LI_Q","LI_PCD","LI_EP","AC"],
    "LI_Q"       => ["LI_Q","LB_PPI","LB_Q","LB_PCD","LB_EP","LI_PPI","LI_PCD","LI_EP","AC"],
    "LI_PCD"     => ["LI_PCD","LB_PPI","LB_Q","LB_PCD","LB_EP","LI_PPI","LI_Q","LI_EP","AC"],
    "LI_EP"      => ["LI_EP","LB_PPI","LB_Q","LB_PCD","LB_EP","LI_PPI","LI_Q","LI_PCD","AC"],
    "LI_PP"      => ["LI_PP","LB_PPI","LB_PP","LB_Q","LB_PCD","LB_EP","LI_PPI","LI_Q","LI_PCD","LI_EP","AC"],
    "LI_PCD_PPI" => ["LI_PCD_PPI","LB_PPI","LB_Q","LB_PCD","LB_EP","LI_PPI","LI_Q","LI_PCD","LI_EP","AC"],
    "LI_PCD_PP"  => ["LI_PCD_PP","LB_PP","LB_PCD","LB_EP","LI_PP","LI_PCD","LI_EP","AC"],
    "LB_Q"       => ["LB_Q","LB_PPI","LB_PCD","LB_EP","LI_PPI","LI_Q","LI_PCD","LI_EP","AC"],
    "LB_PCD"     => ["LB_PCD","LB_PPI","LB_Q","LB_EP","LI_PPI","LI_Q","LI_PCD","LI_EP","AC"],
    "LB_EP"      => ["LB_EP","LB_PPI","LB_Q","LB_PCD","LI_PPI","LI_Q","LI_PCD","LI_EP","AC"],
    "LB_PP"      => ["LB_PP","LB_PPI","LB_Q","LB_PCD","LB_EP","LI_PPI","LI_PP","LI_Q","LI_PCD","LI_EP","AC"],
    "LB_PCD_PPI" => ["LB_PCD_PPI","LB_PPI","LB_Q","LB_PCD","LB_EP","LI_PCD_PPI","LI_PPI","LI_Q","LI_PCD","LI_EP","AC"],
    "LB_PCD_PP"  => ["LB_PCD_PP","LB_PP","LB_PCD","LB_EP","LI_PCD_PP","LI_PP","LI_PCD","LI_EP","AC"],
    "LI_I"       => ["LI_I","LB_PPI","LB_Q","LB_PCD","LB_EP","LI_PPI","LI_Q","LI_PCD","LI_EP","AC"],
    "B1"         => ["AC"],
    "B2"         => ["AC"],
    "AC"         => ["AC"]
)

for (mv_str, lista) in REMANEJAMENTO
    haskey(MOD_TO_INT, mv_str) || continue
    iv = MOD_TO_INT[mv_str]
    for (pos, mo_str) in enumerate(lista)
        if haskey(MOD_TO_INT, mo_str)
            PRIO[iv, MOD_TO_INT[mo_str]] = Int8(pos)
        end
    end
end

const REMANEJAMENTO_INT = Dict{Int8, Vector{Int8}}(
    MOD_TO_INT[k] => Int8[MOD_TO_INT[m] for m in v if haskey(MOD_TO_INT, m)]
    for (k, v) in REMANEJAMENTO if haskey(MOD_TO_INT, k)
)

const REMANEJAMENTO_POR_CAND = Dict{Int8, Vector{Tuple{Int8, Int8}}}(
    Int8(io) => sort!(
        Tuple{Int8, Int8}[
            (Int8(iv), PRIO[iv, io])
            for iv in 1:length(ORDEM_GLOBAL_SISU)
            if Int8(iv) != AC_INT && PRIO[iv, io] < Int8(99)
        ],
        by = x -> (x[2], x[1])
    )
    for io in 1:length(ORDEM_GLOBAL_SISU)
)

const DESCRICAO_MODALIDADES = Dict{String, String}(
    "AC"          => "Ampla concorrência",
    "LB_PPI"      => "Candidatos autodeclarados pretos, pardos ou indígenas, com renda familiar bruta ≤ 1,5 SM e escola pública",
    "LB_PP"       => "Candidatos autodeclarados pretos ou pardos, com renda familiar bruta ≤ 1,5 SM e escola pública",
    "LB_I"        => "Candidatos autodeclarados indígenas, com renda familiar bruta ≤ 1,5 SM e escola pública",
    "LB_Q"        => "Candidatos autodeclarados quilombolas, com renda familiar bruta ≤ 1,5 SM e escola pública",
    "LB_PCD"      => "Candidatos com deficiência, com renda familiar bruta ≤ 1,5 SM e escola pública",
    "LB_EP"       => "Candidatos com renda familiar bruta ≤ 1,5 SM e escola pública",
    "LI_PPI"      => "Candidatos autodeclarados pretos, pardos ou indígenas, independente da renda, escola pública",
    "LI_PP"       => "Candidatos autodeclarados pretos ou pardos, independente da renda, escola pública",
    "LI_I"        => "Candidatos autodeclarados indígenas, independente da renda, escola pública",
    "LI_Q"        => "Candidatos autodeclarados quilombolas, independente da renda, escola pública",
    "LI_PCD"      => "Candidatos com deficiência, independente da renda, escola pública",
    "LI_EP"       => "Candidatos independente da renda, escola pública",
    "LI_PCD_PPI"  => "Candidatos com deficiência pretos, pardos ou indígenas, independente da renda, escola pública",
    "LI_PCD_PP"   => "Candidatos com deficiência pretos ou pardos, independente da renda, escola pública",
    "LB_PCD_PPI"  => "Candidatos com deficiência pretos, pardos ou indígenas, renda ≤ 1,5 SM e escola pública",
    "LB_PCD_PP"   => "Candidatos com deficiência pretos ou pardos, renda ≤ 1,5 SM e escola pública"
)

const ChaveHosp = Tuple{Int64, Int8}

struct LinhaEleg
    id_candidato::Int128
    id_curso::Int64
    opcao::Int8
    mod_inscricao::Int8
    mod_hospital::Int8
    prio_remanejamento::Int8
    nota_geral::Float32
    nota_r::Float32
    nota_l::Float32
    nota_m::Float32
    nota_cn::Float32
    nota_ch::Float32
end

struct MetaCursoOciosidade
    id_curso::Int64
    ies::String
    campus::String
    curso::String
    regiao::String
end

struct StatsCursoOciosidade
    id_curso::Int64
    ies::String
    campus::String
    curso::String
    regiao::String
    capacidade::Int
    alocados::Int
    ociosas::Int
    taxa_ocupacao::Float64
end

struct StatsModOciosidade
    sigla::String
    descricao::String
    capacidade::Int
    alocados::Int
    ociosas::Int
    taxa_esvaziamento::Float64
end

function Base.isless(a::LinhaEleg, b::LinhaEleg)
    a.prio_remanejamento < b.prio_remanejamento && return true
    a.prio_remanejamento > b.prio_remanejamento && return false
    a.nota_geral > b.nota_geral && return true
    a.nota_geral < b.nota_geral && return false
    a.nota_r > b.nota_r && return true
    a.nota_r < b.nota_r && return false
    a.nota_l > b.nota_l && return true
    a.nota_l < b.nota_l && return false
    a.nota_m > b.nota_m && return true
    a.nota_m < b.nota_m && return false
    a.nota_cn > b.nota_cn && return true
    a.nota_cn < b.nota_cn && return false
    a.nota_ch > b.nota_ch && return true
    a.nota_ch < b.nota_ch && return false
    return false
end

function get_current_ram_mb()
    return Base.gc_live_bytes() / (1024^2)
end

function ordenar_linhas_canonicamente!(linhas::Vector{LinhaEleg})
    sort!(linhas, by = l -> (
        l.opcao,
        l.mod_hospital == AC_INT ? Int8(0) : Int8(1),
        l.prio_remanejamento,
        l.id_curso,
        l.mod_hospital
    ))
    return linhas
end

function inferir_regiao_curso(r)
    reg_raw = hasproperty(r, :DS_REGIAO) ? string(r.DS_REGIAO) : ""
    reg = replace(strip(reg_raw), "_" => "-")
    if isempty(reg) || reg == "missing"
        uf = hasproperty(r, :SG_UF_CAMPUS) ? uppercase(strip(string(r.SG_UF_CAMPUS))) : ""
        reg = if uf in ("AC","AM","AP","PA","RO","RR","TO") "Norte"
              elseif uf in ("AL","BA","CE","MA","PB","PE","PI","RN","SE") "Nordeste"
              elseif uf in ("DF","GO","MS","MT") "Centro-Oeste"
              elseif uf in ("ES","MG","RJ","SP") "Sudeste"
              elseif uf in ("PR","RS","SC") "Sul"
              else "Outra" end
    end
    return reg
end
