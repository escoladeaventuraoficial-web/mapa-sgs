-- Ambientes da plataforma (decisão de Vagner em 09/12/2026):
--  * SGS – Sistema de Gestão da Segurança (ABNT NBR ISO 21101 completa).
--  * GR  – Gestão de Risco: o mesmo mapa e os mesmos documentos, só com os requisitos mínimos.
-- A empresa escolhe o(s) ambiente(s) no cadastro; o administrador da plataforma pode ajustar.
-- Os documentos são da empresa, não do ambiente: o mesmo requisito usa o mesmo documento
-- no SGS e no GR, e quem passa do GR para o SGS não perde nada.

BEGIN;

ALTER TABLE public.empresas
  ADD COLUMN ambientes text[] NOT NULL DEFAULT '{sgs}'
  CONSTRAINT ambientes_validos CHECK (cardinality(ambientes) >= 1 AND ambientes <@ ARRAY['sgs', 'gr']);

-- Ambientes também só mudam pelo administrador da plataforma (ou no cadastro).
CREATE OR REPLACE FUNCTION public.fn_protege_empresa() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND coalesce(current_setting('sgs.admin_plataforma', true), '') <> 'on'
     AND (NEW.situacao, NEW.liberada_por, NEW.liberada_em, NEW.criada_por, NEW.criada_em, NEW.ambientes)
         IS DISTINCT FROM (OLD.situacao, OLD.liberada_por, OLD.liberada_em, OLD.criada_por, OLD.criada_em, OLD.ambientes) THEN
    RAISE EXCEPTION 'Só o administrador da plataforma libera, suspende ou muda os ambientes da empresa';
  END IF;
  RETURN NEW;
END $$;

-- Lista limpa e ordenada de ambientes ('sgs' antes de 'gr').
CREATE FUNCTION public.fn_ambientes(p text[]) RETURNS text[]
LANGUAGE plpgsql IMMUTABLE SET search_path = public AS $$
DECLARE v text[] := ARRAY(SELECT a FROM unnest(ARRAY['sgs', 'gr']) a WHERE a = ANY (coalesce(p, '{}')));
BEGIN
  IF EXISTS (SELECT 1 FROM unnest(coalesce(p, '{}')) x WHERE x <> ALL (ARRAY['sgs', 'gr'])) THEN
    RAISE EXCEPTION 'Ambiente inválido: use sgs e/ou gr';
  END IF;
  IF cardinality(v) = 0 THEN RAISE EXCEPTION 'Escolha pelo menos um ambiente: SGS ou GR'; END IF;
  RETURN v;
END $$;

-- Cadastro: agora com a escolha do ambiente.
DROP FUNCTION public.sgs_criar_empresa(text, text, text, text, text);
CREATE FUNCTION public.sgs_criar_empresa(p_nome text, p_cnpj text DEFAULT NULL,
                                         p_municipio text DEFAULT '', p_uf text DEFAULT '',
                                         p_nome_pessoa text DEFAULT NULL,
                                         p_ambientes text[] DEFAULT '{sgs}') RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_uid uuid := auth.uid(); v_id uuid; v_amb text[] := public.fn_ambientes(p_ambientes);
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (SELECT 1 FROM public.perfis WHERE id = v_uid) THEN
    RAISE EXCEPTION 'Entre com o seu e-mail antes de criar uma empresa';
  END IF;
  IF EXISTS (SELECT 1 FROM public.empresas WHERE criada_por = v_uid AND situacao = 'aguardando') THEN
    RAISE EXCEPTION 'Você já tem uma empresa aguardando liberação';
  END IF;
  IF (SELECT count(*) FROM public.empresas WHERE criada_por = v_uid) >= 3 THEN
    RAISE EXCEPTION 'Limite de empresas criadas por pessoa atingido. Fale com o administrador da plataforma.';
  END IF;
  INSERT INTO public.empresas (nome, cnpj, municipio, uf, criada_por, ambientes)
  VALUES (trim(p_nome), nullif(regexp_replace(coalesce(p_cnpj, ''), '[^0-9]', '', 'g'), ''),
          trim(coalesce(p_municipio, '')), upper(trim(coalesce(p_uf, ''))), v_uid, v_amb)
  RETURNING id INTO v_id;
  INSERT INTO public.membros (empresa_id, perfil_id, papel, ativo) VALUES (v_id, v_uid, 'admin_sgs', true);
  IF nullif(trim(coalesce(p_nome_pessoa, '')), '') IS NOT NULL THEN
    UPDATE public.perfis SET nome = trim(p_nome_pessoa) WHERE id = v_uid AND nome = '';
  END IF;
  RETURN v_id;
END $$;

-- Lista do administrador: passa a mostrar os ambientes.
DROP FUNCTION public.sgs_admin_empresas();
CREATE FUNCTION public.sgs_admin_empresas()
RETURNS TABLE (id uuid, nome text, cnpj text, municipio text, uf text, situacao public.situacao_empresa,
               criada_em timestamptz, liberada_em timestamptz, responsavel_email text, usuarios bigint,
               ambientes text[])
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.sgs_admin_plataforma() THEN
    RAISE EXCEPTION 'Só o administrador da plataforma vê a lista de empresas';
  END IF;
  RETURN QUERY
  SELECT e.id, e.nome, e.cnpj, e.municipio, e.uf, e.situacao, e.criada_em, e.liberada_em,
         (SELECT p.email FROM public.perfis p WHERE p.id = e.criada_por),
         (SELECT count(*) FROM public.membros m WHERE m.empresa_id = e.id AND m.ativo),
         e.ambientes
    FROM public.empresas e ORDER BY e.situacao, e.criada_em;
END $$;

-- Administrador da plataforma: muda os ambientes contratados.
CREATE FUNCTION public.sgs_definir_ambientes_empresa(p_empresa uuid, p_ambientes text[]) RETURNS text[]
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_amb text[] := public.fn_ambientes(p_ambientes);
BEGIN
  IF NOT public.sgs_admin_plataforma() THEN
    RAISE EXCEPTION 'Só o administrador da plataforma muda os ambientes da empresa';
  END IF;
  PERFORM set_config('sgs.admin_plataforma', 'on', true);
  UPDATE public.empresas SET ambientes = v_amb WHERE id = p_empresa;
  IF NOT FOUND THEN RAISE EXCEPTION 'Empresa não encontrada'; END IF;
  PERFORM set_config('sgs.admin_plataforma', 'off', true);
  RETURN v_amb;
END $$;

REVOKE EXECUTE ON FUNCTION public.fn_ambientes(text[]) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.sgs_criar_empresa(text, text, text, text, text, text[]),
  public.sgs_admin_empresas(), public.sgs_definir_ambientes_empresa(uuid, text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sgs_criar_empresa(text, text, text, text, text, text[]),
  public.sgs_admin_empresas(), public.sgs_definir_ambientes_empresa(uuid, text[]) TO authenticated;

COMMIT;
