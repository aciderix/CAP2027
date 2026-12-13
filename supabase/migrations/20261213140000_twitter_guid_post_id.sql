-- Posts X (sources news_sources.kind = 'twitter', lues via nitter) :
-- le guid stocké devient l'identifiant du post X.
--
-- Contexte : nitter émet le <guid> d'un item tantôt sous forme d'identifiant
-- nu (« 2091189447970656724 », posts récents), tantôt sous forme d'URL dont
-- l'hôte et le suffixe « #m » dépendent de l'instance
-- (http://nitter.meowing.monster/x/status/<id>, http://nitter.mizuki.st/x/status/<id>#m,
-- https://nitter.net/x/status/<id>#m après normalisation des liens).
-- ingest-from-xml dédoublonne sur (source_id, guid) : chaque changement de
-- forme réinsérait le même post. Depuis cette version, le script
-- scripts/ingest_external_rss.py (dépôt cap2027-privacy) normalise le guid
-- en identifiant nu ; cette migration aligne les lignes déjà stockées.
--
-- Seule la ligne la plus ancienne (fetched_at, id) de chaque post est
-- convertie, et seulement si l'identifiant nu n'est pas déjà pris dans la
-- source (contrainte unique (source_id, guid)). Les doublons existants
-- gardent leur guid d'URL : ils ne sont pas supprimés ici.
-- Le guid ne sert qu'au dédoublonnage de l'ingestion (aucune lecture côté
-- app) : la conversion ne change rien à l'affichage.

with cand as (
  select a.id, a.source_id, a.fetched_at,
    substring(btrim(a.guid) from
      '^https?://[^/[:space:]]+/[A-Za-z0-9_]{1,15}/status/([0-9]{1,25})(?:#m)?$') as post_id
  from public.news_articles a
  join public.news_sources s on s.id = a.source_id
  where s.kind = 'twitter'
),
ranked as (
  select c.id, c.post_id,
    row_number() over (partition by c.source_id, c.post_id order by c.fetched_at, c.id) as rn
  from cand c
  where c.post_id is not null
    and not exists (
      select 1 from public.news_articles b
      where b.source_id = c.source_id and b.guid = c.post_id
    )
)
update public.news_articles a
set guid = r.post_id
from ranked r
where r.id = a.id and r.rn = 1;
