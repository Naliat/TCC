function carregar_vagas_processadas()
    df_vagas = CSV.read(CAMINHO_VAGAS, DataFrame)
    filter!(r -> r.QT_VAGAS_CONCORRENCIA > 0, df_vagas)
    mapa_bx = Dict("B1"=>"AC", "B2"=>"AC")
    df_vagas.MOD_AJUSTADA = [get(mapa_bx, string(m), string(m)) for m in df_vagas.MODALIDADE]
    df_vagas.MOD_INT = [get(MOD_TO_INT, m, Int8(-1)) for m in df_vagas.MOD_AJUSTADA]
    filter!(r -> r.MOD_INT > 0 && r.QT_VAGAS_CONCORRENCIA > 0, df_vagas)
    df_vagas_agrupado = combine(groupby(df_vagas, [:ID_CURSO, :MOD_INT]), :QT_VAGAS_CONCORRENCIA => maximum => :QT_VAGAS_CONCORRENCIA)

    capacidade = Dict{ChaveHosp, Int}()
    sizehint!(capacidade, nrow(df_vagas_agrupado))
    for r in eachrow(df_vagas_agrupado)
        capacidade[(r.ID_CURSO, r.MOD_INT)] = r.QT_VAGAS_CONCORRENCIA
    end
    return df_vagas_agrupado, capacidade, df_vagas
end

function carregar_candidatos_processados()
    mapa_bx = Dict("B1"=>"AC", "B2"=>"AC")
    df_cand = CSV.read(CAMINHO_CONCORRENCIA, DataFrame,
        select=[:ID_CANDIDATO, :ID_CURSO, :OPCAO, :MODALIDADE_INSCRICAO,
                :NOTA_CANDIDATO, :NOTA_R, :NOTA_L, :NOTA_M, :NOTA_CN, :NOTA_CH])
    filter!(r -> r.OPCAO in (1, 2) && !ismissing(r.ID_CANDIDATO) && !ismissing(r.ID_CURSO), df_cand)
    df_cand.ID_CANDIDATO = Int128.(df_cand.ID_CANDIDATO)
    df_cand.ID_CURSO = Int64.(df_cand.ID_CURSO)
    df_cand.OPCAO = Int8.(df_cand.OPCAO)
    unique!(df_cand, [:ID_CANDIDATO, :OPCAO])
    sort!(df_cand, [:ID_CANDIDATO, :OPCAO])
    df_cand.MOD_AJUSTADA = [get(mapa_bx, string(m), string(m)) for m in df_cand.MODALIDADE_INSCRICAO]
    df_cand.MOD_INT = [get(MOD_TO_INT, m, Int8(-1)) for m in df_cand.MOD_AJUSTADA]
    return df_cand
end

function carregar_dados()
    df_vagas_agrupado, capacidade, df_vagas = carregar_vagas_processadas()
    df_cand = carregar_candidatos_processados()
    return df_vagas_agrupado, df_cand, capacidade, df_vagas
end

function mapear_modalidades_e_capacidades_curso(capacidade::Dict{ChaveHosp,Int})
    mods_por_curso  = Dict{Int64, Vector{Int8}}()
    cap_total_curso = Dict{Int64, Int}()
    for ((c, m), cap) in capacidade
        cap_total_curso[c] = get(cap_total_curso, c, 0) + cap
        if m != AC_INT
            push!(get!(mods_por_curso, c, Int8[]), m)
        end
    end
    for lista_m in values(mods_por_curso)
        sort!(lista_m)
    end
    return mods_por_curso, cap_total_curso
end

function identificar_elegiveis_transbordo_ac(cursos::Vector{Int64}, ops::Vector{Int8},
                                             n_geral::Vector{Float32}, n_r::Vector{Float32},
                                             n_l::Vector{Float32}, n_m::Vector{Float32},
                                             n_cn::Vector{Float32}, n_ch::Vector{Float32},
                                             cap_total_curso::Dict{Int64, Int})
    n_rows = length(cursos)
    elegivel_transbordo_ac = falses(n_rows)
    rows_por_curso = Dict{Int64, Vector{Int32}}()
    sizehint!(rows_por_curso, length(cap_total_curso))
    @inbounds for i in 1:n_rows
        push!(get!(rows_por_curso, cursos[i], Int32[]), Int32(i))
    end
    for (c, idxs) in rows_por_curso
        cap_c = get(cap_total_curso, c, 0)
        cap_c == 0 && continue
        sort!(idxs, by = idx -> (
            -n_geral[idx], -n_r[idx], -n_l[idx], -n_m[idx], -n_cn[idx], -n_ch[idx]
        ))
        cnt_op1 = 0
        m_idxs  = length(idxs)
        @inbounds for (pos, idx) in enumerate(idxs)
            elegivel_transbordo_ac[idx] = true
            if ops[idx] == Int8(1)
                cnt_op1 += 1
            end
            if cnt_op1 >= cap_c && pos < m_idxs
                nxt = idxs[pos + 1]
                if n_geral[idx] != n_geral[nxt] || n_r[idx] != n_r[nxt] ||
                   n_l[idx] != n_l[nxt] || n_m[idx] != n_m[nxt] ||
                   n_cn[idx] != n_cn[nxt] || n_ch[idx] != n_ch[nxt]
                    break
                end
            end
        end
    end
    empty!(rows_por_curso)
    return elegivel_transbordo_ac
end

function obter_modalidade_outra_opcao(ids::Vector{Int128}, mods::Vector{Int8}, i::Int, n_rows::Int)
    cid = ids[i]
    if i > 1 && ids[i-1] == cid
        return mods[i-1]
    elseif i < n_rows && ids[i+1] == cid
        return mods[i+1]
    else
        return Int8(-1)
    end
end

function expandir_elegibilidade(df_cand::DataFrame, capacidade::Dict{ChaveHosp,Int})
    n_rows = nrow(df_cand)
    linhas = Vector{LinhaEleg}()
    sizehint!(linhas, n_rows * 4)

    ids     = df_cand.ID_CANDIDATO::Vector{Int128}
    cursos  = df_cand.ID_CURSO::Vector{Int64}
    ops     = df_cand.OPCAO::Vector{Int8}
    mods    = df_cand.MOD_INT::Vector{Int8}
    n_geral = Float32.(coalesce.(df_cand.NOTA_CANDIDATO, 0.0f0))::Vector{Float32}
    n_r     = Float32.(coalesce.(df_cand.NOTA_R,         0.0f0))::Vector{Float32}
    n_l     = Float32.(coalesce.(df_cand.NOTA_L,         0.0f0))::Vector{Float32}
    n_m     = Float32.(coalesce.(df_cand.NOTA_M,         0.0f0))::Vector{Float32}
    n_cn    = Float32.(coalesce.(df_cand.NOTA_CN,        0.0f0))::Vector{Float32}
    n_ch    = Float32.(coalesce.(df_cand.NOTA_CH,        0.0f0))::Vector{Float32}

    mods_por_curso, cap_total_curso = mapear_modalidades_e_capacidades_curso(capacidade)
    elegivel_transbordo_ac = identificar_elegiveis_transbordo_ac(
        cursos, ops, n_geral, n_r, n_l, n_m, n_cn, n_ch, cap_total_curso
    )

    quotas_vazias = Int8[]

    for i in 1:n_rows
        @inbounds begin
            cid   = ids[i]
            mv    = mods[i]
            curso = cursos[i]
            op    = ops[i]
            mod_other = obter_modalidade_outra_opcao(ids, mods, i, n_rows)

            if haskey(capacidade, (curso, AC_INT))
                mod_ac = mv > 0 ? mv : (mod_other > 0 ? mod_other : AC_INT)
                push!(linhas, LinhaEleg(
                    cid, curso, op, mod_ac, AC_INT, Int8(1),
                    n_geral[i], n_r[i], n_l[i], n_m[i], n_cn[i], n_ch[i]
                ))
            end

            quotas_curso = get(mods_por_curso, curso, quotas_vazias)
            pode_ac_cota = elegivel_transbordo_ac[i]
            for mo in quotas_curso
                p1 = mv > 0 ? PRIO[mo, mv] : Int8(99)
                p2 = mod_other > 0 ? PRIO[mo, mod_other] : Int8(99)
                melhor_prio = p1 <= p2 ? p1 : p2
                melhor_mod  = p2 < p1 ? mod_other : mv

                if melhor_prio < Int8(99)
                    if melhor_mod != AC_INT || pode_ac_cota
                        push!(linhas, LinhaEleg(
                            cid, curso, op, melhor_mod, mo, melhor_prio,
                            n_geral[i], n_r[i], n_l[i], n_m[i], n_cn[i], n_ch[i]
                        ))
                    end
                end
            end
        end
    end
    empty!(mods_por_curso)
    empty!(cap_total_curso)
    GC.gc()
    return linhas
end

function notas_distintas(a::LinhaEleg, b::LinhaEleg)
    return a.prio_remanejamento != b.prio_remanejamento ||
           a.nota_geral         != b.nota_geral         ||
           a.nota_r             != b.nota_r             ||
           a.nota_l             != b.nota_l             ||
           a.nota_m             != b.nota_m             ||
           a.nota_cn            != b.nota_cn            ||
           a.nota_ch            != b.nota_ch
end

function calcular_ranks(linhas::Vector{LinhaEleg})
    por_hosp = Dict{ChaveHosp, Vector{LinhaEleg}}()
    for l in linhas
        push!(get!(por_hosp, (l.id_curso, l.mod_hospital), LinhaEleg[]), l)
    end

    ranks = Dict{Tuple{ChaveHosp, Int128}, Int64}()
    sizehint!(ranks, length(linhas))

    for (hosp, grupo) in por_hosp
        sort!(grupo)
        r = 1
        @inbounds ranks[(hosp, grupo[1].id_candidato)] = r
        @inbounds for i in 2:length(grupo)
            if notas_distintas(grupo[i], grupo[i-1])
                r += 1
            end
            ranks[(hosp, grupo[i].id_candidato)] = r
        end
        empty!(grupo)
    end
    empty!(por_hosp)
    GC.gc()
    return ranks
end

function construir_grafo_cursos(df_cand::DataFrame)
    cursos_por_cand = Dict{Int128, Vector{Int64}}()
    sizehint!(cursos_por_cand, nrow(df_cand))

    ids = df_cand.ID_CANDIDATO
    cursos = df_cand.ID_CURSO

    @inbounds for i in 1:length(ids)
        push!(get!(cursos_por_cand, ids[i], Int64[]), cursos[i])
    end

    cursos_unicos = sort!(unique(cursos))
    curso_para_id = Dict(c => i for (i, c) in enumerate(cursos_unicos))
    id_para_curso = Dict(i => c for (i, c) in enumerate(cursos_unicos))
    n = length(cursos_unicos)

    grafo = SimpleGraph(n)

    est = length(cursos_por_cand) ÷ 2
    I = Int[]; sizehint!(I, est)
    J = Int[]; sizehint!(J, est)
    V = Float64[]; sizehint!(V, est)

    for c_list in values(cursos_por_cand)
        if length(c_list) == 2
            @inbounds u, v = curso_para_id[c_list[1]], curso_para_id[c_list[2]]
            if u > v; u, v = v, u; end
            push!(I, u); push!(J, v); push!(V, 1.0)
            add_edge!(grafo, u, v)
        end
    end

    pesos = sparse(I, J, V, n, n)

    empty!(cursos_por_cand)
    GC.gc()
    return grafo, id_para_curso, curso_para_id, pesos
end

function construir_pesos_arestas_metis(grafo::SimpleGraph, pesos::SparseMatrixCSC{Float64, Int64})
    adjwgt = Vector{Int32}(undef, 2 * ne(grafo))
    idx = 1
    for e in edges(grafo)
        u, v = src(e), dst(e)
        gu, gv = u, v
        if gu > gv; gu, gv = gv, gu; end
        w = Int32(round(pesos[gu, gv]))
        w = max(w, Int32(1))
        adjwgt[idx]   = w
        adjwgt[idx+1] = w
        idx += 2
    end
    return adjwgt
end

function decompor_grafo_metis(grafo::SimpleGraph,
                              pesos::SparseMatrixCSC{Float64, Int64},
                              k::Int)
    n = nv(grafo)
    n < 2 && return [[v for v in vertices(grafo)]]
    k = min(k, n)

    construir_pesos_arestas_metis(grafo, pesos)
    part = Metis.partition(grafo, k; alg = :KWAY)

    blocos = [Int[] for _ in 1:k]
    @inbounds for v in 1:n
        push!(blocos[part[v]], v)
    end

    filter!(!isempty, blocos)
    return blocos
end

function identificar_fronteira(df_cand::DataFrame, clus_map::Dict{Int64,Int})
    cursos_por_cand = Dict{Int128, Set{Int64}}()
    ids = df_cand.ID_CANDIDATO
    cursos = df_cand.ID_CURSO

    @inbounds for i in 1:length(ids)
        push!(get!(cursos_por_cand, ids[i], Set{Int64}()), cursos[i])
    end

    fronteira = Set{Int128}()
    for (cid, conj_cursos) in cursos_por_cand
        length(conj_cursos) < 2 && continue
        clusters = Set(get(clus_map, c, -1) for c in conj_cursos)
        length(clusters) > 1 && push!(fronteira, cid)
    end
    return fronteira
end

function opcao_minima_global(df_cand::DataFrame)
    minimo = Dict{Int128, Int8}()
    ids = df_cand.ID_CANDIDATO
    ops = df_cand.OPCAO
    @inbounds for i in 1:length(ids)
        cid = ids[i]
        minimo[cid] = min(get(minimo, cid, typemax(Int8)), ops[i])
    end
    return minimo
end
