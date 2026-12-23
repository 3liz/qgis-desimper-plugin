-- Add surface_m column to projets table
ALTER TABLE IF EXISTS desimper.projets
    ADD COLUMN IF NOT EXISTS surface_m NUMERIC(10, 2) DEFAULT NULL;


--------------- Vigilance point "BV des ouvrages" -----------------
-- The "bassins d'apport" (internal and external) drawn by the user for a storage surface
-- must follow the current topography: their water must flow into the storage surface according
-- to the D8 flow directions (raster_d8, computed from the DEM of the initial state).
-- A point is created on the storage surface when more than 20 % of its "bassins d'apport"
-- flows elsewhere.

-- 1. New type of vigilance point
-- The functions find the types by their code, never by their id
INSERT INTO desimper.nomenclature_vigilance (code, libelle, description)
VALUES (
    'BV_OUVRAGE',
    'Bassins d''apport des ouvrages incohérents',
    'Les bassins d''apport de la surface de stockage ne suivent pas la topographie actuelle du site, votre projet nécessitera donc la modification des pentes du site d''étude'
)
ON CONFLICT (code) DO NOTHING;


-- 2. Water exchanges between surfaces, from the D8 flow directions
-- Generic function: for a list of surfaces, says where the water of each surface goes
-- (to which other surface, or outside of all of them), through which passage points,
-- and which area of the source surface drains through each passage.
CREATE OR REPLACE FUNCTION desimper.hydro_echanges_surfaces(
    p_ids   text[],        -- identifiants des surfaces
    p_geoms geometry[])    -- géométries des surfaces, dans le même ordre
RETURNS TABLE(source text, cible text, passage int,
              surface_m2 double precision, nb_cellules int, geom geometry)
LANGUAGE plpgsql VOLATILE
-- The recursive climb (lab below) joins es_cel on its indexes (id, down_id): a hash or merge
-- join would read the whole table at each step of the recursion, which is much slower
SET enable_hashjoin = off
SET enable_mergejoin = off
AS $$
#variable_conflict use_column
DECLARE
    g      desimper.hydro_grille%ROWTYPE;
    i      int;
    v_geom geometry;
    v_cell double precision;
BEGIN
    IF cardinality(p_ids) IS DISTINCT FROM cardinality(p_geoms) THEN
        RAISE EXCEPTION 'p_ids et p_geoms doivent avoir le même nombre d''éléments';
    END IF;
    SELECT * INTO g FROM desimper.hydro_grille;
    v_cell := abs(g.sx * g.sy);

    -- 1. Cells of each surface, with their downstream cell
    DROP TABLE IF EXISTS pg_temp.es_cel;
    CREATE TEMP TABLE es_cel (id bigint, down_id bigint, surf int);

    FOR i IN 1 .. cardinality(p_geoms) LOOP
        v_geom := p_geoms[i];
        IF ST_SRID(v_geom) <> g.srid THEN
            v_geom := ST_Transform(v_geom, g.srid);
        END IF;
        v_geom := ST_MakeValid(v_geom);

        -- The downstream cell is NULL for a cell without direction (pit, nodata)
        -- or flowing out of the grid by its left or right side
        INSERT INTO es_cel (id, down_id, surf)
        SELECT px.id,
               CASE WHEN c.code IS NOT NULL AND px.col + c.dc BETWEEN 0 AND g.ncols - 1
                    THEN px.id + c.dl * g.ncols + c.dc END,
               i
        FROM desimper.raster_d8 t
        CROSS JOIN LATERAL desimper.hydro_pixels(ST_Clip(t.rast, 1, v_geom, true)) px
        LEFT JOIN desimper.hydro_codes_d8 c ON c.code = px.val::int
        WHERE t.rast && v_geom
          AND ST_Intersects(ST_ConvexHull(t.rast), v_geom);
    END LOOP;

    -- Overlapping surfaces: a cell is only kept in the first one
    DELETE FROM es_cel a USING es_cel b WHERE a.id = b.id AND a.surf > b.surf;
    CREATE INDEX ON es_cel (id);
    CREATE INDEX ON es_cel (down_id);
    ANALYZE es_cel;

    -- 2 to 4. Passages, climb inside each surface, grouping and balance
    RETURN QUERY
    WITH RECURSIVE sortie AS (            -- cells whose downstream cell is in another surface
        SELECT c.id, c.surf, coalesce(d.surf, 0) AS vers
        FROM es_cel c
        LEFT JOIN es_cel d ON d.id = c.down_id
        WHERE d.surf IS DISTINCT FROM c.surf
    ), site AS (                          -- grouping of the contiguous exit cells
        SELECT x.id, x.surf, x.vers, x.pt,
               ST_ClusterDBSCAN(x.pt, 1.5 * abs(g.sx), 1)
                   OVER (PARTITION BY x.surf, x.vers) AS no
        FROM (SELECT s.id, s.surf, s.vers,
                     ST_SetSRID(ST_MakePoint(g.x0 + ((s.id % g.ncols) + 0.5) * g.sx,
                                             g.y0 + ((s.id / g.ncols) + 0.5) * g.sy),
                                g.srid) AS pt
              FROM sortie s) x
    ), lab(id, surf, depart) AS (         -- climb upstream inside the surface
        SELECT s.id, s.surf, s.id FROM sortie s
        UNION ALL
        SELECT u.id, l.surf, l.depart
        FROM lab l
        JOIN es_cel u ON u.down_id = l.id AND u.surf = l.surf
    ), amont AS (
        SELECT st.surf, st.vers, st.no, count(*) AS n_cel
        FROM lab l JOIN site st ON st.id = l.depart
        GROUP BY st.surf, st.vers, st.no
    ), pts AS (
        SELECT st.surf, st.vers, st.no, count(*) AS n_pass, ST_Collect(st.pt) AS g_pass
        FROM site st
        GROUP BY st.surf, st.vers, st.no
    )
    SELECT p_ids[a.surf],
           CASE WHEN a.vers = 0 THEN 'extérieur' ELSE p_ids[a.vers] END,
           (row_number() OVER (PARTITION BY a.surf, a.vers ORDER BY a.n_cel DESC))::int,
           a.n_cel * v_cell,
           p.n_pass::int,
           p.g_pass
    FROM amont a
    JOIN pts p ON p.surf = a.surf AND p.vers = a.vers AND p.no = a.no
    ORDER BY 1, 2, 4 DESC;

    DROP TABLE pg_temp.es_cel;
END $$;

COMMENT ON FUNCTION desimper.hydro_echanges_surfaces(p_ids text[], p_geoms geometry[]) IS 'Échanges d''eau entre des surfaces, d''après les directions D8 (raster_d8) : pour chaque surface source, les surfaces cibles vers lesquelles son eau s''écoule (''extérieur'' si elle sort de toutes les surfaces), avec un passage par groupe de cellules de sortie contiguës (numérotés par surface drainée décroissante), la surface drainée par ce passage (m²), son nombre de cellules de sortie et leurs points.
Une cellule commune à plusieurs surfaces n''est gardée que dans la première de la liste.
Utilisée seulement par la méthode echanges de desimper.calculer_vigilance_bv_ouvrage().';


-- 2b. Automatic "bassin d'apport" of the storage surfaces
-- Real watershed of each storage surface (storage surface included), computed from the D8 flow
-- directions of the initial state. It is shown to the user as a guide to draw the "bassins d'apport",
-- and reused by the vigilance point BV_OUVRAGE: it only depends on the geometry of the storage
-- surface, so it is not recomputed when only the "bassins d'apport" change.
-- Filled by desimper.calculer_bassin_apport_automatique(), never by the user: no
-- aa_before_insert_or_update() trigger, whose topology rules would cut the watershed.
CREATE TABLE IF NOT EXISTS desimper.bassins_apport_automatique (
    id integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    -- A single automatic "bassin d'apport" per storage surface (needed by the upsert),
    -- deleted with its storage surface
    fk_id_surface integer NOT NULL UNIQUE REFERENCES desimper.surfaces_projet(id) ON DELETE CASCADE,
    -- Copied from the storage surface, like in vigilance: the Lizmap filters by variant
    -- accept no join
    fk_id_variante integer NOT NULL REFERENCES desimper.variantes(id) ON DELETE CASCADE,
    geom geometry(MultiPolygon,2154) NOT NULL,
    surface_m numeric(15,2),
    cree_le timestamp without time zone DEFAULT (now())::timestamp(0) without time zone,
    modifie_le timestamp without time zone DEFAULT (now())::timestamp(0) without time zone,
    login text
);

-- fk_id_surface is already indexed by its UNIQUE constraint
CREATE INDEX IF NOT EXISTS bassins_apport_automatique_fk_id_variante_idx
ON desimper.bassins_apport_automatique USING btree (fk_id_variante);
CREATE INDEX IF NOT EXISTS bassins_apport_automatique_geom_idx
ON desimper.bassins_apport_automatique USING gist (geom);

COMMENT ON TABLE desimper.bassins_apport_automatique IS 'Table stockant le bassin d''apport automatique de chaque surface de stockage : son bassin versant réel (surface de stockage incluse), calculé d''après les directions D8 de la topographie actuelle par desimper.calculer_bassin_apport_automatique(). Il sert de repère pour dessiner les bassins d''apport et au calcul du point de vigilance BV_OUVRAGE. Rempli automatiquement par des triggers : ne pas modifier à la main.';
COMMENT ON COLUMN desimper.bassins_apport_automatique.id IS 'Identifiant unique du bassin d''apport automatique';
COMMENT ON COLUMN desimper.bassins_apport_automatique.fk_id_surface IS 'Surface de stockage dont c''est le bassin versant réel (un seul bassin par surface)';
COMMENT ON COLUMN desimper.bassins_apport_automatique.fk_id_variante IS 'Variante de la surface de stockage, copiée pour filtrer les bassins par variante dans Lizmap';
COMMENT ON COLUMN desimper.bassins_apport_automatique.geom IS 'Géométrie du bassin d''apport automatique, surface de stockage incluse';
COMMENT ON COLUMN desimper.bassins_apport_automatique.surface_m IS 'Surface du bassin d''apport automatique (m²), surface de stockage incluse';
COMMENT ON COLUMN desimper.bassins_apport_automatique.cree_le IS 'Date de création du bassin d''apport automatique';
COMMENT ON COLUMN desimper.bassins_apport_automatique.modifie_le IS 'Date du dernier calcul du bassin d''apport automatique';
COMMENT ON COLUMN desimper.bassins_apport_automatique.login IS 'Utilisateur de la surface de stockage, copié depuis celle-ci';


-- Computation and recording of the automatic "bassin d'apport" of a storage surface
CREATE OR REPLACE FUNCTION desimper.calculer_bassin_apport_automatique(id_surface integer) RETURNS geometry
    LANGUAGE plpgsql
    AS $$
DECLARE
    surface record;
    bassin_automatique geometry;
BEGIN

    SELECT sp.geom, sp.fk_id_variante, sp.login
    INTO surface
    FROM desimper.surfaces_projet AS sp
    WHERE sp.id = id_surface;

    -- The surface is being deleted: its automatic "bassin d'apport" goes by ON DELETE CASCADE
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    -- Real watershed of the storage surface (storage surface included). Not simplified, so that
    -- the comparison of calculer_vigilance_bv_ouvrage() loses no area. Polygons only and
    -- MultiPolygon, for the typed column.
    bassin_automatique = ST_Multi(
        ST_CollectionExtract(ST_MakeValid(desimper.hydro_bassin_polygone(surface.geom)), 3)
    );

    -- Storage surface outside of the D8 raster: no outdated watershed is kept
    IF bassin_automatique IS NULL OR ST_IsEmpty(bassin_automatique) THEN
        DELETE FROM desimper.bassins_apport_automatique AS baa
        WHERE baa.fk_id_surface = id_surface;

        RETURN NULL;
    END IF;

    -- Upsert rather than delete + insert: the id of the automatic "bassin d'apport" stays the same
    INSERT INTO desimper.bassins_apport_automatique (fk_id_surface, fk_id_variante, geom, surface_m, login)
    VALUES (
        id_surface,
        surface.fk_id_variante,
        bassin_automatique,
        round(ST_Area(bassin_automatique)::numeric, 2),
        surface.login
    )
    ON CONFLICT (fk_id_surface) DO UPDATE SET
        fk_id_variante = EXCLUDED.fk_id_variante,
        geom = EXCLUDED.geom,
        surface_m = EXCLUDED.surface_m,
        modifie_le = now()::timestamp(0) without time zone,
        login = EXCLUDED.login;

    RETURN bassin_automatique;
END;
$$;

COMMENT ON FUNCTION desimper.calculer_bassin_apport_automatique(id_surface integer) IS 'Calcule (ou recalcule) le bassin d''apport automatique d''une surface de stockage : son bassin versant réel, surface de stockage incluse (desimper.hydro_bassin_polygone(), non simplifié). L''enregistre dans bassins_apport_automatique et le renvoie ; renvoie NULL et supprime l''ancien bassin s''il n''est pas calculable.
Ne vérifie ni que la surface est une surface de stockage, ni que les directions D8 sont chargées : c''est le rôle de l''appelant, desimper.calculer_vigilance_bv_ouvrage().';


-- 3. Computation of the vigilance point of a storage surface
-- Two methods, chosen by the parameter methode (the triggers use the default one):
-- - 'bassin_versant' (default): share of the "bassins d'apport" outside the real watershed
--   of the storage surface (its automatic "bassin d'apport"). Water leaving a "bassin d'apport"
--   and coming back into it is inside the real watershed, so it is not counted as a leak;
-- - 'echanges': share of the "bassins d'apport" whose water leaves them towards the outside
--   at its first step out of them (hydro_echanges_surfaces()). Kept to compare both methods,
--   and to go back to it by changing the default value.
-- The automatic "bassin d'apport" is recorded whatever the method, even without drawn
-- "bassins d'apport". With recalculer_bassin = false (triggers on the "bassins d'apport"),
-- the recorded one is reused: it only depends on the geometry of the storage surface.

-- Previous versions of this function had fewer parameters: without dropping them, the versions
-- would exist side by side and a call with one or two arguments would be ambiguous
DROP FUNCTION IF EXISTS desimper.calculer_vigilance_bv_ouvrage(integer);
DROP FUNCTION IF EXISTS desimper.calculer_vigilance_bv_ouvrage(integer, text);

CREATE OR REPLACE FUNCTION desimper.calculer_vigilance_bv_ouvrage(
    id_surface integer,
    methode text DEFAULT 'bassin_versant',
    recalculer_bassin boolean DEFAULT true
) RETURNS json
    LANGUAGE plpgsql
    AS $$
DECLARE
    -- Share (%) of the "bassins d'apport" flowing elsewhere than into the storage surface
    -- above which the point is created: below, the leaks are attributed to the drawing
    -- of the edges and to the 1 m pixels
    seuil_part_hors_ouvrage constant double precision := 20;
    surface record;
    geom_bassins geometry;
    -- Real watershed of the storage surface (its automatic "bassin d'apport"), and for the
    -- method 'bassin_versant' both surfaces without the storage surface itself
    bv_reel geometry;
    bv_reel_sans_ouvrage geometry;
    bassins_sans_ouvrage geometry;
    surface_bassins double precision;
    surface_hors_ouvrage double precision;
    part_hors_ouvrage double precision;
BEGIN

    -- Check the method first: a wrong call must not remove the current point
    IF methode IS NULL OR methode NOT IN ('bassin_versant', 'echanges') THEN
        RETURN json_build_object(
            'status', 'error',
            'message', format('Méthode inconnue : %s (bassin_versant ou echanges)', methode)
        );
    END IF;

    -- Remove the previous point of the surface (also when there is no point anymore)
    DELETE FROM desimper.vigilance AS v
    WHERE v.fk_id_surface = id_surface
    AND v.fk_vigilance = 'BV_OUVRAGE';

    SELECT sp.geom, sp.est_stockage, sp.login, sp.fk_id_variante
    INTO surface
    FROM desimper.surfaces_projet AS sp
    WHERE sp.id = id_surface;

    -- The surface is being deleted (its "bassins d'apport" are deleted by ON DELETE CASCADE)
    IF NOT FOUND THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'La surface passée en paramètre n''existe pas'
        );
    END IF;

    -- The rule only concerns the storage surfaces: a surface which is not a storage surface
    -- (anymore) has no automatic "bassin d'apport" either
    IF NOT surface.est_stockage THEN
        DELETE FROM desimper.bassins_apport_automatique AS baa
        WHERE baa.fk_id_surface = id_surface;

        RETURN json_build_object(
            'status', 'success',
            'message', 'La surface n''est pas une surface de stockage'
        );
    END IF;

    -- The D8 flow directions are loaded separately: nothing to compare without them,
    -- and no watershed computed from removed D8 flow directions is kept
    IF NOT EXISTS (SELECT 1 FROM desimper.hydro_grille) THEN
        DELETE FROM desimper.bassins_apport_automatique AS baa
        WHERE baa.fk_id_surface = id_surface;

        RETURN json_build_object(
            'status', 'success',
            'message', 'Pas de directions d''écoulement D8'
        );
    END IF;

    -- Automatic "bassin d'apport", computed before reading the drawn "bassins d'apport":
    -- it is the guide used to draw them, so it is recorded even when there is none yet.
    -- It only depends on the geometry of the storage surface: when only its "bassins d'apport"
    -- change (recalculer_bassin = false), the recorded one is reused, which avoids the long
    -- climb of hydro_bassin_polygone()
    IF NOT recalculer_bassin THEN
        SELECT baa.geom
        INTO bv_reel
        FROM desimper.bassins_apport_automatique AS baa
        WHERE baa.fk_id_surface = id_surface;
    END IF;

    -- Also computed when none is recorded yet (e.g. D8 loaded after the storage surface was drawn)
    IF recalculer_bassin OR bv_reel IS NULL THEN
        bv_reel = desimper.calculer_bassin_apport_automatique(id_surface);
    END IF;

    -- All the "bassins d'apport" of the storage surface, internal and external, as a single surface:
    -- the water may cross several of them before reaching the storage surface
    WITH bassins AS (
        SELECT ba.geom
        FROM desimper.bassins_apport AS ba
        WHERE ba.fk_id_surface = id_surface

        UNION ALL

        SELECT bae.geom
        FROM desimper.bassins_apport_externes AS bae
        WHERE bae.fk_id_surface = id_surface
    )
    SELECT ST_Union(ST_MakeValid(b.geom))
    INTO geom_bassins
    FROM bassins AS b;

    IF geom_bassins IS NULL THEN
        RETURN json_build_object(
            'status', 'success',
            'message', 'La surface de stockage n''a pas de bassin d''apport'
        );
    END IF;

    IF methode = 'bassin_versant' THEN
        -- Real watershed of the storage surface (automatic "bassin d'apport" above),
        -- from the D8 flow directions of the initial state
        IF bv_reel IS NULL OR ST_IsEmpty(bv_reel) THEN
            RETURN json_build_object(
                'status', 'success',
                'message', 'Bassin versant de l''ouvrage non calculable'
            );
        END IF;

        -- The storage surface is removed from both surfaces: a "bassin d'apport" cannot cover it,
        -- so the share is computed on the drawn area around the storage surface only
        bv_reel_sans_ouvrage = ST_Difference(ST_MakeValid(bv_reel), surface.geom);
        bassins_sans_ouvrage = ST_Difference(geom_bassins, surface.geom);

        -- Part of the drawn "bassins d'apport" whose water does not reach the storage surface
        -- in the initial state. The real watershed upstream of the drawing is not counted:
        -- the rule compares the flows inside the drawn "bassins d'apport" only.
        surface_bassins = ST_Area(bassins_sans_ouvrage);
        surface_hors_ouvrage = ST_Area(ST_Difference(bassins_sans_ouvrage, bv_reel_sans_ouvrage));

    ELSE
        -- Method 'echanges': where the water of the "bassins d'apport" goes at its first step
        -- out of them. The storage surface is passed first: a pixel on the edge between both
        -- surfaces is kept in the storage surface.
        -- Every cell of the "bassins d'apport" drains through one of the passages:
        -- the sum of the drained areas is the area of the "bassins d'apport".
        WITH echanges AS (
            SELECT e.cible, e.surface_m2
            FROM desimper.hydro_echanges_surfaces(
                ARRAY['ouvrage', 'bassin'],
                ARRAY[surface.geom, geom_bassins]
            ) AS e
            WHERE e.source = 'bassin'
        )
        SELECT
            SUM(e.surface_m2),
            -- Outside of all the surfaces ('extérieur'): the water does not reach the storage surface
            COALESCE(SUM(e.surface_m2) FILTER (WHERE e.cible <> 'ouvrage'), 0)
        INTO surface_bassins, surface_hors_ouvrage
        FROM echanges AS e;
    END IF;

    -- Nothing to compare: "bassins d'apport" outside the D8 raster (method 'echanges'),
    -- or entirely under the storage surface
    IF surface_bassins IS NULL OR surface_bassins = 0 THEN
        RETURN json_build_object(
            'status', 'success',
            'message', 'Pas de surface de bassin d''apport à comparer'
        );
    END IF;

    part_hors_ouvrage = 100 * surface_hors_ouvrage / surface_bassins;

    -- ST_PointOnSurface rather than ST_Centroid: the centroid of a L-shaped surface
    -- may be outside the surface
    IF part_hors_ouvrage > seuil_part_hors_ouvrage THEN
        INSERT INTO desimper.vigilance (fk_id_surface, fk_id_variante, fk_vigilance, valeur, geom, login)
        VALUES (
            id_surface,
            surface.fk_id_variante,
            'BV_OUVRAGE',
            round(part_hors_ouvrage::numeric, 2),
            ST_Multi(ST_PointOnSurface(surface.geom)),
            surface.login
        );
    END IF;

    RETURN json_build_object(
        'status', 'success',
        'message', 'ok',
        'methode', methode,
        'part_hors_ouvrage', round(part_hors_ouvrage::numeric, 2),
        'vigilance', part_hors_ouvrage > seuil_part_hors_ouvrage
    );

END;
$$;

COMMENT ON FUNCTION desimper.calculer_vigilance_bv_ouvrage(id_surface integer, methode text, recalculer_bassin boolean) IS 'Recalcule le point de vigilance BV_OUVRAGE d''une surface de stockage : calcule la part (en %) de ses bassins d''apport (internes et externes, surface de stockage exclue) dont l''eau ne s''écoule pas vers elle d''après les directions D8 de la topographie actuelle. Un point est créé si cette part dépasse 20 %.
Enregistre aussi, quelle que soit la méthode et même sans bassin d''apport dessiné, le bassin d''apport automatique de la surface (son bassin versant réel, desimper.calculer_bassin_apport_automatique()). Avec recalculer_bassin = false (triggers des bassins d''apport), le bassin automatique déjà enregistré est réutilisé, car il ne dépend que de la géométrie de la surface ; il est calculé s''il n''y en a pas encore.
Deux méthodes, au choix du paramètre methode :
- bassin_versant (par défaut, utilisée par les triggers) : part des bassins d''apport hors du bassin versant réel de la surface de stockage (son bassin d''apport automatique), surface de stockage retirée des deux côtés ;
- echanges : part des bassins d''apport dont l''eau sort vers l''extérieur au premier pas hors d''eux (desimper.hydro_echanges_surfaces()). L''eau qui sort puis revient dans les bassins d''apport y est comptée comme ne s''écoulant pas vers la surface de stockage.
L''ancien point de la surface est supprimé. Aucun point n''est créé si la surface n''est pas une surface de stockage, si elle n''a pas de bassin d''apport ou s''il n''y a pas de directions D8 ; dans le premier et le dernier cas, le bassin d''apport automatique est aussi supprimé. Une méthode inconnue renvoie une erreur sans toucher au point ni au bassin automatique.';


-- 4. Trigger function: also recompute the new point
CREATE OR REPLACE FUNCTION desimper.detecter_vigilance() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN

    IF TG_TABLE_NAME = 'surfaces_projet' THEN
        -- The slope and the flow towards the storage surface only change with its geometry,
        -- and only concern the storage surfaces.
        -- A deleted surface loses its points by ON DELETE CASCADE: nothing to do.
        IF TG_OP = 'UPDATE'
            AND ST_Equals(NEW.geom, OLD.geom)
            AND NEW.est_stockage = OLD.est_stockage
        THEN
            RETURN NULL;
        END IF;

        PERFORM desimper.calculer_vigilance_pente(NEW.id);
        PERFORM desimper.calculer_vigilance_bv_ouvrage(NEW.id);

    ELSIF TG_TABLE_NAME = 'resultats_pluie_surface_stockage' THEN
        -- compute_storage_height() deletes then inserts the results of the storage surface:
        -- the point is recomputed with them, and removed when the computation fails
        IF TG_OP = 'DELETE' THEN
            PERFORM desimper.lire_coef_concentration(OLD.fk_id_surface_stockage);
        ELSE
            PERFORM desimper.lire_coef_concentration(NEW.fk_id_surface_stockage);
        END IF;

    ELSIF TG_TABLE_NAME IN ('bassins_apport', 'bassins_apport_externes') THEN
        -- The flow towards the storage surface only depends on the geometry of its "bassins d'apport"
        IF TG_OP = 'UPDATE'
            AND ST_Equals(NEW.geom, OLD.geom)
            AND NEW.fk_id_surface = OLD.fk_id_surface
        THEN
            RETURN NULL;
        END IF;

        -- The storage surface itself has not changed: its recorded automatic "bassin d'apport"
        -- (real watershed) is reused rather than recomputed
        IF TG_OP IN ('INSERT', 'UPDATE') THEN
            PERFORM desimper.calculer_vigilance_bv_ouvrage(NEW.fk_id_surface, recalculer_bassin => false);
        END IF;

        -- The previous storage surface loses this "bassin d'apport"
        -- (when it is deleted itself, the function only returns an error)
        IF TG_OP = 'DELETE' OR (TG_OP = 'UPDATE' AND NEW.fk_id_surface <> OLD.fk_id_surface) THEN
            PERFORM desimper.calculer_vigilance_bv_ouvrage(OLD.fk_id_surface, recalculer_bassin => false);
        END IF;
    END IF;

    RETURN NULL;
END;
$$;

COMMENT ON FUNCTION desimper.detecter_vigilance() IS 'Fonction trigger qui recalcule les points de vigilance d''une surface de stockage : la pente et les bassins versants quand la géométrie de la surface ou son caractère de stockage change (desimper.calculer_vigilance_pente(), desimper.calculer_vigilance_bv_ouvrage(), qui recalcule aussi son bassin d''apport automatique), les bassins versants quand ses bassins d''apport (internes ou externes) changent (desimper.calculer_vigilance_bv_ouvrage(), en réutilisant le bassin d''apport automatique enregistré), le coefficient de concentration quand les résultats de la méthode des pluies changent (desimper.lire_coef_concentration()).';

DROP TRIGGER IF EXISTS detecter_vigilance ON desimper.bassins_apport;
CREATE TRIGGER detecter_vigilance
    AFTER INSERT OR UPDATE OR DELETE ON desimper.bassins_apport
    FOR EACH ROW EXECUTE FUNCTION desimper.detecter_vigilance();

DROP TRIGGER IF EXISTS detecter_vigilance ON desimper.bassins_apport_externes;
CREATE TRIGGER detecter_vigilance
    AFTER INSERT OR UPDATE OR DELETE ON desimper.bassins_apport_externes
    FOR EACH ROW EXECUTE FUNCTION desimper.detecter_vigilance();


-- 5. Points and automatic "bassins d'apport" of the existing storage surfaces
-- (nothing is done without the D8 flow directions)
SELECT desimper.calculer_vigilance_bv_ouvrage(sp.id)
FROM desimper.surfaces_projet AS sp
WHERE sp.est_stockage;


-- 6. Description of the vigilance points
COMMENT ON TABLE desimper.vigilance IS 'Points de vigilance des surfaces de stockage, calculés automatiquement par des triggers (pente sous la surface, coefficient de concentration, bassins versants incohérents avec la topographie actuelle)';
