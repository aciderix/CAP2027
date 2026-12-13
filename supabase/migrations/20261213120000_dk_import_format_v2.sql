-- Demos Kratos : format d'export version 2 (exports publiés depuis le 02/12/2026).
--
-- Écarts avec la version 1, relevés sur les exports du 10/12/2026 par
-- `demos_kratos_check.py --schema` (dépôt aciderix/cap2027-privacy) :
--   - candidates[].photoUrl retiré des deux fichiers. Il valait null pour
--     tous les candidats en v1 : photo_url reste null, comme avant ;
--   - statements[].explanation ajouté au fichier match : {agree, disagree}
--     (deux textes courts) ou null. Conservé dans une nouvelle colonne ;
--   - le reste est identique (les ajouts de meta étaient déjà là en v1 et
--     sont conservés tels quels dans dk_imports.meta).
--
-- dk_import accepte donc les versions 1 et 2 ; une autre version reste
-- refusée (rien n'est modifié). Seuls changements par rapport à la fonction
-- de 20261018130000_demos_kratos_mirror.sql : le contrôle de version et la
-- colonne explanation.

alter table public.dk_match_statements add column if not exists explanation jsonb
  check (explanation is null or jsonb_typeof(explanation) = 'object');
comment on column public.dk_match_statements.explanation is
  'Export Demos Kratos v2 : {agree, disagree}, textes expliquant chaque réponse ; null si absent.';

create or replace function public.dk_import(p_payload jsonb, p_file_name text)
returns jsonb
language plpgsql
set search_path to ''
as $$
declare
  v_meta   jsonb := p_payload -> 'meta';
  v_hash   text  := p_payload -> 'meta' ->> 'contentHash';
  v_kind   text;
  v_key    text;
  v_count  text;
  v_linked int := 0;
begin
  case v_meta ->> 'format'
    when 'demos-kratos/programmes' then v_kind := 'programmes';
    when 'demos-kratos/match'      then v_kind := 'match';
    else raise exception 'dk_import: format inconnu %', v_meta ->> 'format';
  end case;
  -- v2 (02/12/2026) : candidates[].photoUrl retiré (toujours null en v1, la
  -- colonne reste à null) et statements[].explanation ajouté (Match).
  if coalesce(v_meta ->> 'version', '') not in ('1', '2') then
    raise exception 'dk_import: version % non supportée', v_meta ->> 'version';
  end if;
  if coalesce(v_hash, '') = '' then
    raise exception 'dk_import: meta.contentHash absent';
  end if;
  for v_key, v_count in select key, value from jsonb_each_text(v_meta -> 'counts') loop
    if jsonb_array_length(coalesce(p_payload -> v_key, '[]'::jsonb)) <> v_count::int then
      raise exception 'dk_import: meta.counts.% = % mais % éléments',
        v_key, v_count, jsonb_array_length(coalesce(p_payload -> v_key, '[]'::jsonb));
    end if;
  end loop;

  -- Un seul import à la fois.
  perform pg_advisory_xact_lock(hashtext('public.dk_import'));

  if v_hash = (select content_hash from public.dk_imports
               where kind = v_kind order by imported_at desc, id desc limit 1) then
    return jsonb_build_object('kind', v_kind, 'skipped', true, 'content_hash', v_hash);
  end if;

  if v_kind = 'programmes' then
    delete from public.dk_affinities where true;
    delete from public.dk_syntheses where true;
    delete from public.dk_measure_themes where true;
    delete from public.dk_measures where true;
    delete from public.dk_candidates where true;
    delete from public.dk_themes where true;

    insert into public.dk_themes (id, slug, label, sort_order, url)
    select t ->> 'id', t ->> 'slug', t ->> 'label', (t ->> 'order')::int, t ->> 'url'
    from jsonb_array_elements(p_payload -> 'themes') t;

    insert into public.dk_candidates (id, slug, full_name, party, short_bio, official_site_url,
                                      photo_url, measure_count, theme_counts, url)
    select c ->> 'id', c ->> 'slug', c ->> 'fullName', c ->> 'party', nullif(c ->> 'shortBio', ''),
           c ->> 'officialSiteUrl', c ->> 'photoUrl', coalesce((c ->> 'measureCount')::int, 0),
           coalesce(c -> 'themeCounts', '{}'::jsonb), c ->> 'url'
    from jsonb_array_elements(p_payload -> 'candidates') c;

    insert into public.dk_measures (id, candidate_id, title, description, exact_quote, source_url, url)
    select m ->> 'id', m ->> 'candidateId', m ->> 'title', m ->> 'description',
           m ->> 'exactQuote', m ->> 'sourceUrl', m ->> 'url'
    from jsonb_array_elements(p_payload -> 'measures') m;

    insert into public.dk_measure_themes (measure_id, theme_id, position)
    select m ->> 'id', t.value, t.ord - 1
    from jsonb_array_elements(p_payload -> 'measures') m,
         jsonb_array_elements_text(m -> 'themeIds') with ordinality t(value, ord);

    insert into public.dk_syntheses (candidate_id, scope, theme_id, summary, key_measure_ids, key_figures, url)
    select s ->> 'candidateId', s ->> 'scope', s ->> 'themeId', s ->> 'summary',
           array(select jsonb_array_elements_text(coalesce(s -> 'keyMeasureIds', '[]'::jsonb))),
           coalesce(s -> 'keyFigures', '[]'::jsonb), s ->> 'url'
    from jsonb_array_elements(p_payload -> 'syntheses') s;

    insert into public.dk_affinities (candidate_a_id, candidate_b_id, theme_id, distribution,
                                      points, commentary, url)
    select a ->> 'candidateAId', a ->> 'candidateBId', a ->> 'themeId',
           case when jsonb_typeof(a -> 'distribution') = 'object' then a -> 'distribution' end,
           coalesce(a -> 'points', '[]'::jsonb), a ->> 'commentary', a ->> 'url'
    from jsonb_array_elements(p_payload -> 'affinities') a;

    insert into public.dk_candidate_links (candidate_id, dk_candidate_id)
    select c.id, d.id from public.candidates c join public.dk_candidates d on d.slug = c.slug
    on conflict do nothing;
    get diagnostics v_linked = row_count;
  else
    delete from public.dk_match_stances where true;
    delete from public.dk_match_statements where true;
    delete from public.dk_match_candidates where true;

    insert into public.dk_match_statements (id, text, theme_id, theme_slug, theme_label, sort_order,
                                            explanation)
    select s ->> 'id', s ->> 'text', s -> 'theme' ->> 'id', s -> 'theme' ->> 'slug',
           s -> 'theme' ->> 'label', (s ->> 'order')::int,
           case when jsonb_typeof(s -> 'explanation') = 'object' then s -> 'explanation' end
    from jsonb_array_elements(p_payload -> 'statements') s;

    insert into public.dk_match_candidates (id, slug, full_name, party, photo_url, url)
    select c ->> 'id', c ->> 'slug', c ->> 'fullName', c ->> 'party', c ->> 'photoUrl', c ->> 'url'
    from jsonb_array_elements(p_payload -> 'candidates') c;

    insert into public.dk_match_stances (statement_id, candidate_id, stance)
    select s ->> 'statementId', s ->> 'candidateId', s ->> 'stance'
    from jsonb_array_elements(p_payload -> 'stances') s;

    insert into public.dk_candidate_links (candidate_id, dk_candidate_id)
    select c.id, d.id from public.candidates c join public.dk_match_candidates d on d.slug = c.slug
    on conflict do nothing;
    get diagnostics v_linked = row_count;
  end if;

  insert into public.dk_imports (kind, file_name, content_hash, generated_at, format_version, counts, meta)
  values (v_kind, p_file_name, v_hash, (v_meta ->> 'generatedAt')::timestamptz,
          (v_meta ->> 'version')::int, coalesce(v_meta -> 'counts', '{}'::jsonb), v_meta);

  return jsonb_build_object('kind', v_kind, 'skipped', false, 'content_hash', v_hash,
                            'counts', v_meta -> 'counts', 'candidates_linked', v_linked);
end;
$$;

revoke all on function public.dk_import(jsonb, text) from public, anon, authenticated;
grant execute on function public.dk_import(jsonb, text) to service_role;
