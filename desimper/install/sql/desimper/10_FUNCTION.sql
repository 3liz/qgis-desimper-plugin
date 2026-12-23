--
-- PostgreSQL database dump
--






SET statement_timeout = 0;
SET lock_timeout = 0;


SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;

SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

-- aa_before_insert_or_update()
CREATE FUNCTION desimper.aa_before_insert_or_update() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    newjsonb jsonb;
    -- Topology: label of the edited object, used in the error messages
    libelle_objet text;
    -- Topology: label of the objects it must not overlap, used in the error messages
    libelle_voisins text;
    -- Topology: variant and project of the edited object
    id_variante_objet integer;
    id_projet_objet integer;
    geom_projet geometry;
    -- Topology: geometry of the edited object cut off by the project and by its neighbours
    geom_decoupee geometry;
    -- Topology: union of the objects of the same type and variant intersecting the edited object
    geom_voisins geometry;
BEGIN

    -- Convert record to jsonb to be able to test if a field exists
    newjsonb = to_jsonb(NEW);

    -- CREE_LE / MODIFIE_LE
    IF newjsonb ? 'cree_le' THEN
        IF TG_OP = 'INSERT' THEN
            NEW.cree_le = now()::timestamp(0) without time zone;
        END IF;
    END IF;

    IF newjsonb ? 'modifie_le' THEN
        NEW.modifie_le = now()::timestamp(0) without time zone;
    END IF;

    -- GEOM / COMMUNE PRINCIPALE / SURFACE / SECTEUR HYDROLOGIQUE
    IF newjsonb ? 'geom' THEN
        -- Do not modify the geometry if geom field has not been changed
        IF TG_OP = 'INSERT' OR NOT (
                ST_Equals(OLD.geom, NEW.geom)
                OR
                ST_Equals(NEW.geom, ST_ReducePrecision(NEW.geom, 0.05))
            )
        THEN
            -- Reduce geometry precision
            NEW.geom = ST_ReducePrecision(NEW.geom, 0.05);

            -- Set commune principale
            IF newjsonb ? 'fk_commune_principale' THEN
                SELECT c.code_insee INTO NEW.fk_commune_principale
                FROM desimper.communes AS c
                WHERE ST_Intersects(c.geom, NEW.geom)
                ORDER BY ST_Area(
                    ST_CollectionExtract(
                        ST_Intersection(ST_MakeValid(c.geom), ST_MakeValid(NEW.geom)),
                        3
                    )
                ) DESC
                LIMIT 1;
            END IF;

            -- Set hydrological sector
            IF newjsonb ? 'fk_id_secteur_hydrologique' THEN
                SELECT s.id INTO NEW.fk_id_secteur_hydrologique
                FROM desimper.secteurs_hydrologiques AS s
                WHERE ST_Intersects(s.geom, NEW.geom)
                ORDER BY ST_Area(
                    ST_CollectionExtract(
                        ST_Intersection(ST_MakeValid(s.geom), ST_MakeValid(NEW.geom)),
                        3
                    )
                ) DESC
                LIMIT 1;
            END IF;

            -- Set surface
            IF newjsonb ? 'surface_m' THEN
                NEW.surface_m = ST_Area(NEW.geom);
            END IF;
        END IF;
    END IF;

    -- Set parent project with surfaces
    IF newjsonb ? 'fk_id_projet' AND TG_TABLE_NAME = 'surfaces_projet' THEN
        SELECT p.fk_id_projet INTO NEW.fk_id_projet
        FROM desimper.variantes AS p
        WHERE p.id = NEW.fk_id_variante
        LIMIT 1;
    END IF;

    -- PERMEABILITY (variants only)
    -- permeabilite is deduced from the choice of the user (hypothese_permeabilite):
    -- value of the hypothesis in the nomenclature, or value entered by the user
    -- (permeabilite_utilisateur) for the choice "AUTRE".
    -- permeabilite stays the only value read by the computations (compute_storage_height()...).
    -- Without choice (variant created before version 12, or by a client unaware of the choice),
    -- permeabilite is kept as sent.
    -- Placed before the topology, which returns early for the other tables.
    -- Nested IF: the fields of variantes must only be read for this table (see TOPOLOGY below).
    IF TG_TABLE_NAME = 'variantes' THEN
        IF NEW.hypothese_permeabilite = 'AUTRE' THEN
            -- If the entered value is empty,
            -- the constraint variantes_permeabilite_utilisateur_autre_check rejects the row
            NEW.permeabilite = NEW.permeabilite_utilisateur;
        ELSE
            -- One of the hypotheses, or no choice: an entered value is cleared.
            -- It is not used, may remain in the hidden form field, and would be misleading in the popups.
            NEW.permeabilite_utilisateur = NULL;

            IF NEW.hypothese_permeabilite IS NOT NULL THEN
                SELECT n.permeabilite INTO NEW.permeabilite
                FROM desimper.nomenclature_hypotheses_permeabilite AS n
                WHERE n.code = NEW.hypothese_permeabilite;
            END IF;
        END IF;
    END IF;

    -- TOPOLOGY (surfaces, "bassins d'apport" and "bassins d'apport externes" only)
    -- Done last, on the geometry already snapped on the 5 cm grid.
    -- The fields specific to each table are read in separate blocks:
    -- PL/pgSQL fails on a field that does not exist in the table, even in a condition that is false.
    IF TG_TABLE_NAME NOT IN ('surfaces_projet', 'bassins_apport', 'bassins_apport_externes') THEN
        RETURN NEW;
    END IF;

    IF TG_TABLE_NAME = 'surfaces_projet' THEN
        libelle_objet = 'La surface';
        libelle_voisins = 'd''autres surfaces';

        -- Nothing to check if neither the geometry nor the variant has changed
        IF TG_OP = 'UPDATE'
            AND ST_Equals(NEW.geom, OLD.geom)
            AND NEW.fk_id_variante = OLD.fk_id_variante
        THEN
            RETURN NEW;
        END IF;

        id_variante_objet = NEW.fk_id_variante;
    ELSE
        -- "bassins_apport" and "bassins_apport_externes": both are attached to a storage surface
        IF TG_TABLE_NAME = 'bassins_apport' THEN
            libelle_objet = 'Le bassin d''apport';
            libelle_voisins = 'd''autres bassins d''apport ou des surfaces de stockage';
        ELSE
            libelle_objet = 'Le bassin d''apport externe';
            libelle_voisins = 'd''autres bassins d''apport externes';
        END IF;

        -- Nothing to check if neither the geometry nor the storage surface has changed
        IF TG_OP = 'UPDATE'
            AND ST_Equals(NEW.geom, OLD.geom)
            AND NEW.fk_id_surface = OLD.fk_id_surface
        THEN
            RETURN NEW;
        END IF;

        -- The variant of a "bassin d'apport" (external or not) is the one of its storage surface
        SELECT s.fk_id_variante INTO id_variante_objet
        FROM desimper.surfaces_projet AS s
        WHERE s.id = NEW.fk_id_surface;
    END IF;

    -- Get the project of the variant
    SELECT p.id, ST_MakeValid(p.geom)
    INTO id_projet_objet, geom_projet
    FROM desimper.variantes AS v
    JOIN desimper.projets AS p ON p.id = v.fk_id_projet
    WHERE v.id = id_variante_objet;

    -- Unknown variant or surface: the foreign keys will reject the row, nothing to check here
    IF id_projet_objet IS NULL THEN
        RETURN NEW;
    END IF;

    IF TG_TABLE_NAME = 'bassins_apport_externes' THEN
        -- Rule 5: the opposite of rule 1, cut off the part inside the project.
        -- Inside the project, the runoff is already counted by the surfaces covered by the
        -- "bassins d'apport" (surfaces_actives): an external one covering it would count it twice.
        -- Only the polygons are kept: an object touching the project only by its edge gives a line.
        geom_decoupee = ST_Multi(ST_CollectionExtract(ST_Difference(NEW.geom, geom_projet), 3));

        IF ST_IsEmpty(geom_decoupee) THEN
            RAISE EXCEPTION '% est entièrement à l''intérieur de son projet (projet n°%).',
                libelle_objet, id_projet_objet;
        END IF;
    ELSE
        -- Rule 1: cut off the part outside the project.
        -- Only the polygons are kept: an object touching the project only by its edge gives a line.
        geom_decoupee = ST_Multi(ST_CollectionExtract(ST_Intersection(NEW.geom, geom_projet), 3));

        IF ST_IsEmpty(geom_decoupee) THEN
            RAISE EXCEPTION '% est entièrement en dehors de son projet (projet n°%).',
                libelle_objet, id_projet_objet;
        END IF;
    END IF;

    -- Rules 2, 3 and 6: cut off the part covering other objects of the same type and variant.
    -- The neighbours are not modified: only the edited object is cut.
    -- ST_Intersects uses the spatial index; a neighbour only touching by an edge is merged too,
    -- but removing it changes nothing.
    IF TG_TABLE_NAME = 'surfaces_projet' THEN
        -- Rule 2: surfaces of the same variant
        SELECT ST_Union(s.geom) INTO geom_voisins
        FROM desimper.surfaces_projet AS s
        WHERE s.fk_id_variante = id_variante_objet
        AND s.id IS DISTINCT FROM NEW.id
        AND ST_Intersects(s.geom, geom_decoupee);
    ELSIF TG_TABLE_NAME = 'bassins_apport' THEN
        -- Rules 3 and 4: other "bassins d'apport" and storage surfaces of the same variant
        SELECT ST_Union(voisins.geom) INTO geom_voisins
        FROM (
            -- Rule 3: other "bassins d'apport" of the same variant
            SELECT ba.geom
            FROM desimper.bassins_apport AS ba
            JOIN desimper.surfaces_projet AS s ON s.id = ba.fk_id_surface
            WHERE s.fk_id_variante = id_variante_objet
            AND ba.id IS DISTINCT FROM NEW.id
            AND ST_Intersects(ba.geom, geom_decoupee)

            UNION ALL

            -- Rule 4: storage surfaces of the same variant.
            -- The rain falling on a storage surface is already counted by compute_storage_height(),
            -- so a "bassin d'apport" must not cover it, or it would be counted twice.
            -- The own storage surface of the "bassin d'apport" is always excluded,
            -- even if est_stockage has not been checked on it.
            SELECT s.geom
            FROM desimper.surfaces_projet AS s
            WHERE s.fk_id_variante = id_variante_objet
            AND (s.est_stockage OR s.id = NEW.fk_id_surface)
            AND ST_Intersects(s.geom, geom_decoupee)
        ) AS voisins;
    ELSE
        -- Rule 6: other "bassins d'apport externes" of the same variant, whatever their storage
        -- surface: the runoff of an area covered by two of them would be counted twice.
        -- The variant (and not the storage surface) is used, like for the "bassins d'apport" (rule 3).
        SELECT ST_Union(bae.geom) INTO geom_voisins
        FROM desimper.bassins_apport_externes AS bae
        JOIN desimper.surfaces_projet AS s ON s.id = bae.fk_id_surface
        WHERE s.fk_id_variante = id_variante_objet
        AND bae.id IS DISTINCT FROM NEW.id
        AND ST_Intersects(bae.geom, geom_decoupee);
    END IF;

    -- geom_voisins is NULL when no neighbour intersects the object
    IF geom_voisins IS NOT NULL THEN
        geom_decoupee = ST_Multi(ST_CollectionExtract(ST_Difference(geom_decoupee, geom_voisins), 3));

        IF ST_IsEmpty(geom_decoupee) THEN
            RAISE EXCEPTION '% se trouve entièrement sous % de la même variante.',
                libelle_objet, libelle_voisins;
        END IF;
    END IF;

    -- Apply the cutting only if something has been cut off
    IF NOT ST_Equals(geom_decoupee, NEW.geom) THEN
        -- The points where the edges cross are not on the 5 cm grid:
        -- snap the result again, like any other geometry
        geom_decoupee = ST_Multi(ST_CollectionExtract(ST_ReducePrecision(geom_decoupee, 0.05), 3));

        -- A remaining piece thinner than the grid disappears when snapped
        IF ST_IsEmpty(geom_decoupee) THEN
            RAISE EXCEPTION '% est trop petit(e) une fois découpé(e) par le projet et les objets voisins.',
                libelle_objet;
        END IF;

        NEW.geom = geom_decoupee;

        -- The surface has been computed above on the geometry before cutting
        IF TG_TABLE_NAME IN ('surfaces_projet', 'bassins_apport_externes') THEN
            NEW.surface_m = ST_Area(NEW.geom);
        END IF;
    END IF;

    RETURN NEW;
END;
$$;


-- FUNCTION aa_before_insert_or_update()
COMMENT ON FUNCTION desimper.aa_before_insert_or_update() IS 'Met automatiquement à jour les champs suivants : cree_le, modifie_le, geom, commune_principale, fk_id_secteur_hydrologique, surface_m.
Pour les variantes, déduit la perméabilité (permeabilite) du choix de l''utilisateur (hypothese_permeabilite) : valeur de l''hypothèse dans nomenclature_hypotheses_permeabilite, ou valeur saisie (permeabilite_utilisateur) pour le choix AUTRE ; sans choix, la perméabilité envoyée est conservée. La valeur saisie est vidée quand le choix n''est pas AUTRE.
Pour les surfaces et les bassins d''apport, applique aussi les règles de topologie :
- la partie de la géométrie en dehors du projet est découpée (erreur si la géométrie est entièrement en dehors) ;
- la partie de la géométrie qui recouvre d''autres objets du même type dans la même variante est découpée ; ces objets voisins ne sont pas modifiés (erreur s''il ne reste rien) ;
- un bassin d''apport est aussi découpé par les surfaces de stockage de sa variante (est_stockage, ou sa propre surface de stockage), déjà comptées dans la surface active par compute_storage_height().
Pour les bassins d''apport externes, la partie de la géométrie à l''intérieur du projet est découpée (erreur si la géométrie est entièrement à l''intérieur) : elle est déjà comptée par les bassins d''apport. La partie qui recouvre d''autres bassins d''apport externes de la même variante est aussi découpée (erreur s''il ne reste rien).
La géométrie découpée est réaccrochée sur la grille de 5 cm et surface_m est recalculée.
Ces règles ne sont appliquées que si la géométrie ou l''objet parent (variante, surface de stockage) a changé.';


-- calculer_bassin_apport_automatique(integer)
CREATE FUNCTION desimper.calculer_bassin_apport_automatique(id_surface integer) RETURNS geometry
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


-- FUNCTION calculer_bassin_apport_automatique(id_surface integer)
COMMENT ON FUNCTION desimper.calculer_bassin_apport_automatique(id_surface integer) IS 'Calcule (ou recalcule) le bassin d''apport automatique d''une surface de stockage : son bassin versant réel, surface de stockage incluse (desimper.hydro_bassin_polygone(), non simplifié). L''enregistre dans bassins_apport_automatique et le renvoie ; renvoie NULL et supprime l''ancien bassin s''il n''est pas calculable.
Ne vérifie ni que la surface est une surface de stockage, ni que les directions D8 sont chargées : c''est le rôle de l''appelant, desimper.calculer_vigilance_bv_ouvrage().';


-- calculer_bassin_versant(integer)
CREATE FUNCTION desimper.calculer_bassin_versant(id_projet integer) RETURNS json
    LANGUAGE plpgsql
    AS $$
DECLARE
    projet_geom geometry;
    bv_geom geometry;
    bv_id integer;
BEGIN

    -- The hydrological data are loaded apart from this plugin
    IF NOT EXISTS (SELECT 1 FROM desimper.hydro_grille) THEN
        RAISE EXCEPTION 'Les données hydrologiques (tables hydro_*) ne sont pas chargées : impossible de calculer le bassin versant.';
    END IF;

    SELECT p.geom INTO projet_geom
    FROM desimper.projets AS p
    WHERE p.id = id_projet;

    IF projet_geom IS NULL THEN
        RAISE EXCEPTION 'Le projet % n''existe pas.', id_projet;
    END IF;

    -- Watershed of the project polygon (project included), simplified at 1 m
    bv_geom = ST_Multi(ST_CollectionExtract(desimper.hydro_bassin_polygone(projet_geom, 1), 3));

    IF bv_geom IS NULL OR ST_IsEmpty(bv_geom) THEN
        RAISE EXCEPTION 'Le bassin versant du projet % n''a pas pu être calculé (projet hors des données hydrologiques ?).', id_projet;
    END IF;

    INSERT INTO desimper.bassins_versants (fk_id_projet, corrige, geom)
    VALUES (id_projet, false, bv_geom)
    ON CONFLICT (fk_id_projet, corrige)
    DO UPDATE SET geom = EXCLUDED.geom
    RETURNING id INTO bv_id;

    RETURN json_build_object(
        'type', 'FeatureCollection',
        'features', json_build_array(
            json_build_object(
                'type', 'Feature',
                'id', bv_id,
                'geometry', ST_AsGeoJSON(bv_geom)::json,
                'properties', json_build_object(
                    'id', bv_id,
                    'fk_id_projet', id_projet,
                    'corrige', false
                )
            )
        )
    );
END;
$$;


-- FUNCTION calculer_bassin_versant(id_projet integer)
COMMENT ON FUNCTION desimper.calculer_bassin_versant(id_projet integer) IS 'Calcule (ou recalcule) le bassin versant automatique d''un projet avec desimper.hydro_bassin_polygone() et l''enregistre dans bassins_versants avec corrige = false.
Le bassin versant corrigé par l''utilisateur n''est pas modifié.
Renvoie le bassin versant en GeoJSON (FeatureCollection).';


-- calculer_ecoulements(integer, double precision, double precision, double precision)
CREATE FUNCTION desimper.calculer_ecoulements(id_projet integer, pas_fleches double precision DEFAULT 5, espacement_lignes double precision DEFAULT 10, marge_lignes double precision DEFAULT 50) RETURNS json
    LANGUAGE plpgsql
    AS $$
DECLARE
    projet_geom geometry;
    nb_fleches integer;
    nb_lignes integer;
BEGIN

    -- The hydrological data are loaded apart from this plugin
    IF NOT EXISTS (SELECT 1 FROM desimper.hydro_grille) THEN
        RAISE EXCEPTION 'Les données hydrologiques (tables hydro_*) ne sont pas chargées : impossible de calculer les écoulements.';
    END IF;

    SELECT p.geom INTO projet_geom
    FROM desimper.projets AS p
    WHERE p.id = id_projet;

    IF projet_geom IS NULL THEN
        RAISE EXCEPTION 'Le projet % n''existe pas.', id_projet;
    END IF;

    -- Replace the previous computation
    DELETE FROM desimper.fleches_ecoulement AS f
    WHERE f.fk_id_projet = id_projet;

    DELETE FROM desimper.lignes_ecoulement AS l
    WHERE l.fk_id_projet = id_projet;

    -- Flow arrows
    INSERT INTO desimper.fleches_ecoulement (fk_id_projet, angle, coherence, nb_cellules, geom)
    SELECT id_projet, f.angle, f.coherence, f.nb_cellules, ST_Transform(f.geom, 2154)
    FROM desimper.hydro_fleches_ecoulement(projet_geom, pas_fleches) AS f
    WHERE f.geom IS NOT NULL
    AND f.angle IS NOT NULL;

    GET DIAGNOSTICS nb_fleches = ROW_COUNT;

    -- Flow lines
    INSERT INTO desimper.lignes_ecoulement (fk_id_projet, depart, longueur, geom)
    SELECT id_projet, l.depart, l.longueur, ST_Transform(l.geom, 2154)
    FROM desimper.hydro_lignes_ecoulement(projet_geom, espacement_lignes, marge_lignes) AS l
    WHERE GeometryType(l.geom) = 'LINESTRING';

    GET DIAGNOSTICS nb_lignes = ROW_COUNT;

    RETURN json_build_object(
        'fk_id_projet', id_projet,
        'nb_fleches', nb_fleches,
        'nb_lignes', nb_lignes
    );
END;
$$;


-- FUNCTION calculer_ecoulements(id_projet integer, pas_fleches double precision, espacement_lignes double precision, marge_lignes double precision)
COMMENT ON FUNCTION desimper.calculer_ecoulements(id_projet integer, pas_fleches double precision, espacement_lignes double precision, marge_lignes double precision) IS 'Calcule (ou recalcule) les flèches et les lignes d''écoulement d''un projet avec desimper.hydro_fleches_ecoulement() et desimper.hydro_lignes_ecoulement(), et les enregistre dans fleches_ecoulement et lignes_ecoulement.
Paramètres : taille des mailles des flèches (m), espacement des départs des lignes (m), prolongement des lignes au-delà du projet (m).
Renvoie le nombre de flèches et de lignes enregistrées.';


-- calculer_vigilance_bv_ouvrage(integer, text, boolean)
CREATE FUNCTION desimper.calculer_vigilance_bv_ouvrage(id_surface integer, methode text DEFAULT 'bassin_versant'::text, recalculer_bassin boolean DEFAULT true) RETURNS json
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


-- FUNCTION calculer_vigilance_bv_ouvrage(id_surface integer, methode text, recalculer_bassin boolean)
COMMENT ON FUNCTION desimper.calculer_vigilance_bv_ouvrage(id_surface integer, methode text, recalculer_bassin boolean) IS 'Recalcule le point de vigilance BV_OUVRAGE d''une surface de stockage : calcule la part (en %) de ses bassins d''apport (internes et externes, surface de stockage exclue) dont l''eau ne s''écoule pas vers elle d''après les directions D8 de la topographie actuelle. Un point est créé si cette part dépasse 20 %.
Enregistre aussi, quelle que soit la méthode et même sans bassin d''apport dessiné, le bassin d''apport automatique de la surface (son bassin versant réel, desimper.calculer_bassin_apport_automatique()). Avec recalculer_bassin = false (triggers des bassins d''apport), le bassin automatique déjà enregistré est réutilisé, car il ne dépend que de la géométrie de la surface ; il est calculé s''il n''y en a pas encore.
Deux méthodes, au choix du paramètre methode :
- bassin_versant (par défaut, utilisée par les triggers) : part des bassins d''apport hors du bassin versant réel de la surface de stockage (son bassin d''apport automatique), surface de stockage retirée des deux côtés ;
- echanges : part des bassins d''apport dont l''eau sort vers l''extérieur au premier pas hors d''eux (desimper.hydro_echanges_surfaces()). L''eau qui sort puis revient dans les bassins d''apport y est comptée comme ne s''écoulant pas vers la surface de stockage.
L''ancien point de la surface est supprimé. Aucun point n''est créé si la surface n''est pas une surface de stockage, si elle n''a pas de bassin d''apport ou s''il n''y a pas de directions D8 ; dans le premier et le dernier cas, le bassin d''apport automatique est aussi supprimé. Une méthode inconnue renvoie une erreur sans toucher au point ni au bassin automatique.';


-- calculer_vigilance_pente(integer)
CREATE FUNCTION desimper.calculer_vigilance_pente(id_surface integer) RETURNS json
    LANGUAGE plpgsql
    AS $$
DECLARE
    -- From 2 to 5 %, the storage surface must be partitioned;
    -- above 5 %, storing water is difficult without modifying the topography
    seuil_pente_cloisonnement constant double precision := 2;
    seuil_pente_forte constant double precision := 5;
    surface record;
    pente double precision;
    code_vigilance text;
BEGIN

    -- Remove the previous slope points of the surface (also when there is no point anymore)
    DELETE FROM desimper.vigilance AS v
    WHERE v.fk_id_surface = id_surface
    AND v.fk_vigilance IN ('PENTE_2_5', 'PENTE_SUP_5');

    SELECT sp.geom, sp.est_stockage, sp.login, sp.fk_id_variante
    INTO surface
    FROM desimper.surfaces_projet AS sp
    WHERE sp.id = id_surface;

    IF NOT FOUND THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'La surface passée en paramètre n''existe pas'
        );
    END IF;

    -- The rule only concerns the storage surfaces
    IF NOT surface.est_stockage THEN
        RETURN json_build_object(
            'status', 'success',
            'message', 'La surface n''est pas une surface de stockage'
        );
    END IF;

    -- Slope under the storage surface: 90th percentile (default of hydro_pente())
    pente = desimper.hydro_pente(surface.geom, 'desimper', 'raster_mnt');

    IF pente IS NULL THEN
        RETURN json_build_object(
            'status', 'success',
            'message', 'Pas de MNT sous la surface de stockage'
        );
    END IF;

    -- Type of vigilance point, from the strongest slope class to the weakest one
    IF pente > seuil_pente_forte THEN
        code_vigilance = 'PENTE_SUP_5';
    ELSIF pente >= seuil_pente_cloisonnement THEN
        code_vigilance = 'PENTE_2_5';
    ELSE
        code_vigilance = NULL;
    END IF;

    -- ST_PointOnSurface rather than ST_Centroid: the centroid of a L-shaped surface
    -- may be outside the surface
    IF code_vigilance IS NOT NULL THEN
        INSERT INTO desimper.vigilance (fk_id_surface, fk_id_variante, fk_vigilance, valeur, geom, login)
        VALUES (
            id_surface,
            surface.fk_id_variante,
            code_vigilance,
            round(pente::numeric, 2),
            ST_Multi(ST_PointOnSurface(surface.geom)),
            surface.login
        );
    END IF;

    RETURN json_build_object(
        'status', 'success',
        'message', 'ok',
        'pente', round(pente::numeric, 2),
        'code_vigilance', code_vigilance
    );

END;
$$;


-- FUNCTION calculer_vigilance_pente(id_surface integer)
COMMENT ON FUNCTION desimper.calculer_vigilance_pente(id_surface integer) IS 'Recalcule les points de vigilance de pente d''une surface de stockage, à partir de la pente sous la surface (centile 90, desimper.hydro_pente()) : PENTE_2_5 si elle est comprise entre 2 et 5 %, PENTE_SUP_5 si elle dépasse 5 %.
Les anciens points de pente de la surface sont supprimés. Aucun point n''est créé si la surface n''est pas une surface de stockage ou s''il n''y a pas de MNT sous elle.';


-- compute_storage_height(integer)
CREATE FUNCTION desimper.compute_storage_height(id_surface_stockage integer) RETURNS json
    LANGUAGE plpgsql
    AS $$
DECLARE
    id_variante_stockage integer;
    id_secteur integer;
    permeabilite_m_s numeric;
    surface_stockage numeric;
    surface_active numeric;
    nb_surfaces_sans_coef integer;
    coeff_concentration numeric;
    permeabilite_mm_h numeric;
    periode record;
    plage record;
    t_debut integer;
    t_fin integer;
    hauteur numeric;
    hauteur_precedente numeric;
    hauteur_max numeric;
    duree_pic integer;
    nb_periodes integer := 0;
    duree_vidange numeric;
BEGIN

    -- Get the variant, the hydrological sector, the permeability and the storage surface area
    SELECT stockage.fk_id_variante, p.fk_id_secteur_hydrologique, v.permeabilite, stockage.surface_m
    INTO id_variante_stockage, id_secteur, permeabilite_m_s, surface_stockage
    FROM desimper.surfaces_projet AS stockage
    JOIN desimper.variantes AS v ON v.id = stockage.fk_id_variante
    JOIN desimper.projets AS p ON p.id = v.fk_id_projet
    WHERE stockage.id = id_surface_stockage;

    -- Check the input data
    IF id_variante_stockage IS NULL THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'La surface de stockage passée en paramètre n''existe pas'
        );
    END IF;

    -- Remove the previous results of the storage surface (also when the computation fails below,
    -- so that no outdated result is kept)
    DELETE FROM desimper.resultats_pluie_surface_stockage AS r
    WHERE r.fk_id_surface_stockage = id_surface_stockage;

    -- A storage surface may only receive water from outside the project:
    -- one "bassin d'apport" or one "bassin d'apport externe" is enough
    IF NOT EXISTS (
        SELECT 1 FROM desimper.bassins_apport AS ba WHERE ba.fk_id_surface = id_surface_stockage
    ) AND NOT EXISTS (
        SELECT 1 FROM desimper.bassins_apport_externes AS bae WHERE bae.fk_id_surface = id_surface_stockage
    ) THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'La surface de stockage n''a pas de bassin d''apport'
        );
    END IF;
    IF id_secteur IS NULL THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'Le projet n''a pas de secteur hydrologique'
        );
    END IF;
    IF permeabilite_m_s IS NULL THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'La variante n''a pas de perméabilité'
        );
    END IF;
    IF COALESCE(surface_stockage, 0) <= 0 THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'La surface de stockage est nulle'
        );
    END IF;

    -- Active surface A = sum of (surface x runoff coefficient):
    -- - of the active surfaces of all the "bassins_apport" of the storage surface
    --   (the surfaces of the project they cover, see fill_surfaces_actives()),
    -- - of the "bassins_apport_externes" of the storage surface (each one with its own coating),
    -- plus the storage surface itself (added below).
    -- The two sums are computed separately: joined in a single query, each row of one side
    -- would be repeated for each row of the other one, and counted several times.
    WITH bassins_internes AS (
        SELECT
            SUM(sa.surface_m * nr.coef_ruissellement) AS surface_active,
            COUNT(*) FILTER (WHERE nr.coef_ruissellement IS NULL) AS nb_sans_coef
        FROM desimper.surfaces_actives AS sa
        JOIN desimper.bassins_apport AS ba ON ba.id = sa.fk_id_bassin_apport
        JOIN desimper.surfaces_projet AS sp ON sp.id = sa.fk_id_surface
        JOIN desimper.nomenclature_revetements AS nr ON nr.code = sp.fk_revetements
        WHERE ba.fk_id_surface = id_surface_stockage
    ),
    bassins_externes AS (
        SELECT
            SUM(bae.surface_m * nr.coef_ruissellement) AS surface_active,
            COUNT(*) FILTER (WHERE nr.coef_ruissellement IS NULL) AS nb_sans_coef
        FROM desimper.bassins_apport_externes AS bae
        JOIN desimper.nomenclature_revetements AS nr ON nr.code = bae.fk_revetements
        WHERE bae.fk_id_surface = id_surface_stockage
    )
    SELECT
        -- SUM is NULL without any row: keep NULL only when both sides are empty (checked below),
        -- otherwise an empty side counts for 0
        CASE
            WHEN bi.surface_active IS NULL AND be.surface_active IS NULL THEN NULL
            ELSE COALESCE(bi.surface_active, 0) + COALESCE(be.surface_active, 0)
        END,
        bi.nb_sans_coef + be.nb_sans_coef
    INTO surface_active, nb_surfaces_sans_coef
    FROM bassins_internes AS bi
    CROSS JOIN bassins_externes AS be;

    IF nb_surfaces_sans_coef > 0 THEN
        RETURN json_build_object(
            'status', 'error',
            'message', format('%s surface(s) active(s) sans coefficient de ruissellement', nb_surfaces_sans_coef)
        );
    END IF;
    IF surface_active IS NULL THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'Les bassins d''apport de la surface de stockage n''ont pas de surface active'
        );
    END IF;

    -- The rain falling directly on the storage surface is entirely stored: runoff coefficient = 1.
    -- The "bassins d'apport" cannot cover a storage surface (see aa_before_insert_or_update()),
    -- so it is not already counted in their active surfaces.
    surface_active = surface_active + surface_stockage * 1;

    -- Concentration coefficient Cc = A / Sp, and permeability converted from m/s to mm/h
    coeff_concentration = surface_active / surface_stockage;
    permeabilite_mm_h = permeabilite_m_s * 1000 * 3600;

    -- Loop through the return periods available for the hydrological sector
    FOR periode IN
        SELECT DISTINCT nm.periode_retour
        FROM desimper.nomenclature_montana AS nm
        WHERE nm.fk_id_secteur_hydrologique = id_secteur
        ORDER BY nm.periode_retour
    LOOP
        hauteur_max = NULL;
        duree_pic = NULL;
        t_debut = 1;

        -- Loop through the rain duration ranges of the return period, from the shortest to the
        -- longest. A range is used from the end of the previous one up to fin_duree_pluie:
        -- the first range starts at 1 minute, and the last one is extended up to 2880 minutes
        FOR plage IN
            SELECT
                nm.a,
                nm.b,
                CASE
                    WHEN LEAD(nm.debut_duree_pluie) OVER (ORDER BY nm.debut_duree_pluie) IS NULL THEN 2880
                    ELSE LEAST(nm.fin_duree_pluie, 2880)
                END AS t_fin
            FROM desimper.nomenclature_montana AS nm
            WHERE nm.fk_id_secteur_hydrologique = id_secteur
            AND nm.periode_retour = periode.periode_retour
            ORDER BY nm.debut_duree_pluie
        LOOP
            t_fin = plage.t_fin;
            hauteur_precedente = NULL;
            FOR t IN t_debut..t_fin LOOP
                hauteur = plage.a * power(t, 1 - plage.b) * coeff_concentration
                    - permeabilite_mm_h * t / 60;

                -- H decreases: the maximum of this range is reached
                EXIT WHEN hauteur < hauteur_precedente;

                IF hauteur_max IS NULL OR hauteur > hauteur_max THEN
                    hauteur_max = hauteur;
                    duree_pic = t;
                END IF;
                hauteur_precedente = hauteur;
            END LOOP;

            t_debut = t_fin + 1;
        END LOOP;

        -- compute the draining time of the storage surface
        duree_vidange = ((hauteur_max/1000*surface_stockage)/(permeabilite_m_s*surface_stockage))/60/60; -- in hours

        -- Store the maximum height to store of the return period and the duration to reach it
        IF hauteur_max IS NOT NULL THEN
            INSERT INTO desimper.resultats_pluie_surface_stockage
                (fk_id_surface_stockage, periode_retour, hauteur_a_stocker, temps_pic, coef_concentration, temps_vidange)
            VALUES
                (id_surface_stockage, periode.periode_retour, round(hauteur_max, 2), duree_pic, round(coeff_concentration, 2), round(duree_vidange));
            nb_periodes = nb_periodes + 1;
        END IF;
    END LOOP;

    -- Refresh the statistics of the table after the DELETE and the INSERT
    ANALYZE desimper.resultats_pluie_surface_stockage;

    IF nb_periodes = 0 THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'Aucun coefficient de Montana exploitable pour le secteur hydrologique du projet'
        );
    END IF;

    RETURN json_build_object(
        'status', 'success',
        'message', 'ok'
    );

END;
$$;


-- FUNCTION compute_storage_height(id_surface_stockage integer)
COMMENT ON FUNCTION desimper.compute_storage_height(id_surface_stockage integer) IS 'Calcule par la méthode des pluies, pour chaque période de retour du secteur hydrologique du projet, la hauteur maximale à stocker (mm) sur une surface de stockage, et la durée de pluie (min) pour l''atteindre, et les enregistre dans la table resultats_pluie_surface_stockage.
La surface active est la somme des surfaces actives de tous ses bassins d''apport (surface x coefficient de ruissellement) et de ses bassins d''apport externes (surface x coefficient de ruissellement de leur revêtement), plus la surface de stockage elle-même avec un coefficient de 1.';


-- creer_bassin_versant_corrige(integer)
CREATE FUNCTION desimper.creer_bassin_versant_corrige(id_projet integer) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE
    bv_id integer;
BEGIN

    -- The corrected watershed already exists
    SELECT bv.id INTO bv_id
    FROM desimper.bassins_versants AS bv
    WHERE bv.fk_id_projet = id_projet
    AND bv.corrige;

    IF bv_id IS NOT NULL THEN
        RETURN bv_id;
    END IF;

    -- Copy the automatic watershed
    INSERT INTO desimper.bassins_versants (fk_id_projet, corrige, geom)
    SELECT bv.fk_id_projet, true, bv.geom
    FROM desimper.bassins_versants AS bv
    WHERE bv.fk_id_projet = id_projet
    AND NOT bv.corrige
    RETURNING id INTO bv_id;

    IF bv_id IS NULL THEN
        RAISE EXCEPTION 'Le projet % n''a pas de bassin versant calculé automatiquement à corriger.', id_projet;
    END IF;

    RETURN bv_id;
END;
$$;


-- FUNCTION creer_bassin_versant_corrige(id_projet integer)
COMMENT ON FUNCTION desimper.creer_bassin_versant_corrige(id_projet integer) IS 'Crée le bassin versant corrigé (corrige = true) d''un projet en copiant son bassin versant automatique.
Ne fait rien s''il existe déjà.
Renvoie l''identifiant du bassin versant corrigé.';


-- detecter_vigilance()
CREATE FUNCTION desimper.detecter_vigilance() RETURNS trigger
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


-- FUNCTION detecter_vigilance()
COMMENT ON FUNCTION desimper.detecter_vigilance() IS 'Fonction trigger qui recalcule les points de vigilance d''une surface de stockage : la pente et les bassins versants quand la géométrie de la surface ou son caractère de stockage change (desimper.calculer_vigilance_pente(), desimper.calculer_vigilance_bv_ouvrage(), qui recalcule aussi son bassin d''apport automatique), les bassins versants quand ses bassins d''apport (internes ou externes) changent (desimper.calculer_vigilance_bv_ouvrage(), en réutilisant le bassin d''apport automatique enregistré), le coefficient de concentration quand les résultats de la méthode des pluies changent (desimper.lire_coef_concentration()).';


-- dupliquer_variante(integer, text, text)
CREATE FUNCTION desimper.dupliquer_variante(id_variante integer, nouveau_libelle text, login_utilisateur text DEFAULT NULL::text) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE
    variante_source record;
    surface_source record;
    id_nouvelle_variante integer;
    id_nouvelle_surface integer;
    -- Matching between the id of each source surface and the id of its copy,
    -- as a JSON object {"<source id>": <copy id>}, used to attach the copied "bassins d'apport"
    correspondance_surfaces jsonb := '{}';
BEGIN

    -- Get the variant to duplicate
    SELECT v.fk_id_projet, v.libelle, v.permeabilite, v.hypothese_permeabilite, v.permeabilite_utilisateur
    INTO variante_source
    FROM desimper.variantes AS v
    WHERE v.id = id_variante;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'La variante % n''existe pas.', id_variante;
    END IF;

    -- The label of the copy is mandatory: it is given by the user (Lizmap action parameter).
    -- trim() also rejects a label made only of spaces.
    IF nouveau_libelle IS NULL OR trim(nouveau_libelle) = '' THEN
        RAISE EXCEPTION 'Le libellé de la nouvelle variante ne peut pas être vide.';
    END IF;

    -- 1. Copy the variant, in the same project.
    -- etat_initial is forced to false by the trigger set_variantes_etat_initial(),
    -- since the project already has an initial state (the source variant or another one).
    -- The permeability choice (hypothese_permeabilite, permeabilite_utilisateur) is copied:
    -- the trigger function aa_before_insert_or_update() deduces permeabilite from it, as for any variant.
    -- permeabilite itself is also copied, for a variant without choice (hypothese_permeabilite empty).
    INSERT INTO desimper.variantes
        (fk_id_projet, libelle, etat_initial, permeabilite, hypothese_permeabilite, permeabilite_utilisateur, login)
    VALUES
        (variante_source.fk_id_projet, nouveau_libelle, false, variante_source.permeabilite,
         variante_source.hypothese_permeabilite, variante_source.permeabilite_utilisateur, login_utilisateur)
    RETURNING id INTO id_nouvelle_variante;

    -- 2. Copy the surfaces one by one, to remember the id of each copy.
    -- No "bassin d'apport" exists yet in the new variant, so the triggers have nothing to compute here.
    FOR surface_source IN
        SELECT sp.id, sp.fk_id_projet, sp.surface_m, sp.geom, sp.fk_usages_surface, sp.fk_revetements, sp.est_stockage
        FROM desimper.surfaces_projet AS sp
        WHERE sp.fk_id_variante = id_variante
        ORDER BY sp.id
    LOOP
        INSERT INTO desimper.surfaces_projet
            (fk_id_projet, fk_id_variante, surface_m, geom, fk_usages_surface, fk_revetements, est_stockage, login)
        VALUES
            (surface_source.fk_id_projet, id_nouvelle_variante, surface_source.surface_m, surface_source.geom,
             surface_source.fk_usages_surface, surface_source.fk_revetements, surface_source.est_stockage,
             login_utilisateur)
        RETURNING id INTO id_nouvelle_surface;

        correspondance_surfaces = correspondance_surfaces
            || jsonb_build_object(surface_source.id::text, id_nouvelle_surface);
    END LOOP;

    -- 3. Copy the "bassins d'apport", attached to the copy of their storage surface.
    -- Done after all the surfaces, so that the topology rules see every surface of the new variant.
    -- The triggers of bassins_apport then fill the active surfaces (fill_surfaces_actives())
    -- and the results of the rain method (compute_storage_height()): they are not copied here.
    INSERT INTO desimper.bassins_apport (fk_id_surface, geom, login)
    SELECT
        (correspondance_surfaces ->> ba.fk_id_surface::text)::integer,
        ba.geom,
        login_utilisateur
    FROM desimper.bassins_apport AS ba
    JOIN desimper.surfaces_projet AS stockage ON stockage.id = ba.fk_id_surface
    WHERE stockage.fk_id_variante = id_variante
    ORDER BY ba.id;

    -- 4. Copy the "bassins d'apport externes" the same way, with their coating.
    -- surface_m is computed again from the geometry by aa_before_insert_or_update(),
    -- and the trigger of bassins_apport_externes computes the results of the rain method again.
    INSERT INTO desimper.bassins_apport_externes (fk_id_surface, fk_revetements, geom, login)
    SELECT
        (correspondance_surfaces ->> bae.fk_id_surface::text)::integer,
        bae.fk_revetements,
        bae.geom,
        login_utilisateur
    FROM desimper.bassins_apport_externes AS bae
    JOIN desimper.surfaces_projet AS stockage ON stockage.id = bae.fk_id_surface
    WHERE stockage.fk_id_variante = id_variante
    ORDER BY bae.id;

    RETURN id_nouvelle_variante;
END;
$$;


-- FUNCTION dupliquer_variante(id_variante integer, nouveau_libelle text, login_utilisateur text)
COMMENT ON FUNCTION desimper.dupliquer_variante(id_variante integer, nouveau_libelle text, login_utilisateur text) IS 'Duplique une variante dans le même projet, avec ses surfaces, ses bassins d''apport et ses bassins d''apport externes.
Les surfaces actives et les résultats de la méthode des pluies ne sont pas copiés : ils sont recalculés par les triggers.
Le libellé de la nouvelle variante est obligatoire.
Renvoie l''identifiant de la nouvelle variante.';


-- fill_contextes_projets(integer)
CREATE FUNCTION desimper.fill_contextes_projets(id_projet integer) RETURNS json
    LANGUAGE plpgsql
    AS $_$
DECLARE 
    contexte record;
    geom_projet geometry;
    login_projet text;
BEGIN

    -- Check if id projet exist
    IF (SELECT COUNT(*) FROM desimper.projets WHERE id = id_projet) = 0 THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'Le projet passé en paramètre n''existe pas'
        );
    END IF;
    
    -- Get the geom and the login of the project
    SELECT ST_CollectionExtract(ST_MakeValid(geom), 3), login
    INTO geom_projet, login_projet
    FROM desimper.projets WHERE id = id_projet;

    -- Clear the table 
    DELETE FROM desimper.contextes_projets WHERE fk_id_projet = id_projet;

    -- Reset the sequence
    PERFORM setval(
        pg_get_serial_sequence('desimper.contextes_projets', 'id'),
        COALESCE((SELECT MAX(id) FROM desimper.contextes_projets), 0) + 1,
        false
    );   

    -- Loop to add all context who intersect the project
    FOR contexte IN SELECT nom_schema, nom_table, code, calcul_indicateur, calcul_contrainte, calcul_couleur
    FROM desimper.liste_contextes
    WHERE to_regclass(format('%I.%I', nom_schema, nom_table)) IS NOT NULL -- avoid errors when a context is listed in liste_contextes but its data has not been imported yet
    LOOP
        EXECUTE format(
            $SQL$
                INSERT INTO desimper.contextes_projets
                    (fk_id_projet, geom, code_contexte, id_objet_contexte, surface_m, login, indicateur, est_contrainte, couleur)
                SELECT
                    %1$L,
                    ST_Multi(ST_CollectionExtract(ST_MakeValid(valid_contexts.geom), 3)),
                    %2$L,
                    valid_contexts.id,
                    ST_Area(valid_contexts.geom),
                    %6$L,
                    (%7$s),
                    (%8$s),
                    (%9$s)
                FROM (
                    SELECT c.id AS id,
                    c.valeur AS valeur,
                    ST_Multi(ST_CollectionExtract(ST_Intersection(%3$L, ST_MakeValid(c.geom)), 3)) AS geom
                    FROM %4$I.%5$I AS c
                    WHERE ST_Intersects(c.geom, %3$L)
                ) AS valid_contexts
                WHERE NOT ST_IsEmpty(valid_contexts.geom) AND ST_Area(valid_contexts.geom) >= 1
            $SQL$,
            id_projet, contexte.code, geom_projet, contexte.nom_schema, contexte.nom_table, login_projet,
            COALESCE(contexte.calcul_indicateur, 'NULL'),
            COALESCE(contexte.calcul_contrainte, 'NULL'),
            COALESCE(contexte.calcul_couleur, 'NULL')
        );
    END LOOP;

    RETURN json_build_object(
            'status', 'success',
            'message', 'ok',
            'rows_inserted', (SELECT COUNT(*) FROM desimper.contextes_projets WHERE fk_id_projet = id_projet),
            'contexts_intersected', (SELECT COUNT(DISTINCT(code_contexte)) FROM desimper.contextes_projets WHERE fk_id_projet = id_projet)
    );

END;
$_$;


-- FUNCTION fill_contextes_projets(id_projet integer)
COMMENT ON FUNCTION desimper.fill_contextes_projets(id_projet integer) IS 'Ajoute à la table contextes_projets les contextes qui intersectent le projet';


-- fill_surfaces_actives(integer)
CREATE FUNCTION desimper.fill_surfaces_actives(id_bassin_apport integer) RETURNS json
    LANGUAGE plpgsql
    AS $$
DECLARE
    id_variante_bassin integer;
    nb_rows integer;
BEGIN

    -- Get the variant of the "bassin_apport", through its storage surface
    SELECT stockage.fk_id_variante INTO id_variante_bassin
    FROM desimper.bassins_apport AS ba
    JOIN desimper.surfaces_projet AS stockage ON stockage.id = ba.fk_id_surface
    WHERE ba.id = id_bassin_apport;

    -- Check if the "bassin_apport" exists
    IF id_variante_bassin IS NULL THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'Le bassin d''apport passé en paramètre n''existe pas'
        );
    END IF;

    -- Remove the previous active surfaces of the "bassin_apport"
    DELETE FROM desimper.surfaces_actives AS sa
    WHERE sa.fk_id_bassin_apport = id_bassin_apport;

    -- Cut every surface of the variant by the "bassin_apport"
    INSERT INTO desimper.surfaces_actives
        (fk_id_bassin_apport, fk_id_surface, geom, surface_m)
    SELECT
        id_bassin_apport,
        inter.id_surface,
        inter.geom,
        ST_Area(inter.geom)
    FROM (
        SELECT
            sp.id AS id_surface,
            ST_Multi(ST_CollectionExtract(
                ST_Intersection(ST_MakeValid(sp.geom), ST_MakeValid(ba.geom)), 3
            )) AS geom
        FROM desimper.bassins_apport AS ba
        -- Surfaces of the same variant intersecting the "bassin_apport"
        JOIN desimper.surfaces_projet AS sp
            ON sp.fk_id_variante = id_variante_bassin
            AND ST_Intersects(sp.geom, ba.geom)
        WHERE ba.id = id_bassin_apport
    ) AS inter
    -- Ignore surfaces only touching the "bassin_apport" (empty or lines/points)
    WHERE NOT ST_IsEmpty(inter.geom)
    AND ST_Area(inter.geom) > 0;

    GET DIAGNOSTICS nb_rows = ROW_COUNT;

    -- Refresh the statistics of the table after the DELETE and the INSERT
    -- (after GET DIAGNOSTICS, which reads the row count of the last command)
    ANALYZE desimper.surfaces_actives;

    RETURN json_build_object(
        'status', 'success',
        'message', 'ok',
        'rows_inserted', nb_rows
    );

END;
$$;


-- FUNCTION fill_surfaces_actives(id_bassin_apport integer)
COMMENT ON FUNCTION desimper.fill_surfaces_actives(id_bassin_apport integer) IS 'Fonction pour (re)calculer les surfaces actives d''un bassin d''apport : les surfaces de la variante du bassin d''apport sont découpées par ce bassin d''apport';


-- hydro_bassin_point(geometry, double precision)
CREATE FUNCTION desimper.hydro_bassin_point(p_point geometry, p_rayon double precision DEFAULT 0) RETURNS geometry
    LANGUAGE plpgsql
    SET enable_hashjoin TO 'off'
    SET enable_mergejoin TO 'off'
    AS $$
DECLARE
    g         desimper.hydro_grille%ROWTYPE;
    v_snap    geometry;
    v_lig     int;
    v_col     int;
    v_centre  geometry;
    v_depart  bigint;
    v_noeud   bigint;
    v_elem    geometry;
    v_entrants bigint[];
    v_partiel  geometry;
    v_res      geometry;
    v_fenetre  double precision := 1000;   -- demi-largeur de la fenêtre hors nœud (m)
BEGIN
    SELECT * INTO g FROM desimper.hydro_grille;
    IF ST_SRID(p_point) <> g.srid THEN
        p_point := ST_Transform(p_point, g.srid);
    END IF;

    -- 1. Recalage sur un sommet du réseau (= centre d'une cellule de cours d'eau)
    v_lig := floor((ST_Y(p_point) - g.y0) / g.sy);
    v_col := floor((ST_X(p_point) - g.x0) / g.sx);
    v_centre := ST_SetSRID(ST_MakePoint(g.x0 + (v_col + 0.5) * g.sx,
                                        g.y0 + (v_lig + 0.5) * g.sy), g.srid);

    SELECT dp.geom INTO v_snap
    FROM desimper.hydro_troncons t
    CROSS JOIN LATERAL ST_DumpPoints(t.geom) dp
    WHERE ST_DWithin(t.geom, p_point, greatest(p_rayon, abs(g.sx)))
      AND (ST_DWithin(dp.geom, p_point, p_rayon)
           OR ST_DWithin(dp.geom, v_centre, abs(g.sx) / 100))
    ORDER BY ST_Distance(dp.geom, p_point)
    LIMIT 1;

    IF v_snap IS NOT NULL THEN
        v_lig := floor((ST_Y(v_snap) - g.y0) / g.sy);
        v_col := floor((ST_X(v_snap) - g.x0) / g.sx);
        v_centre := ST_SetSRID(ST_MakePoint(g.x0 + (v_col + 0.5) * g.sx,
                                            g.y0 + (v_lig + 0.5) * g.sy), g.srid);
    END IF;
    v_depart := v_lig::bigint * g.ncols + v_col;

    -- 2. Nœud (bassin élémentaire) contenant la cellule de départ.
    --    Hors de tout nœud (petits bassins côtiers ou îlots sans cours d'eau de plus
    --    de SEUIL_FIN), le bassin est petit et entièrement en zone non couverte :
    --    on le calcule dans une fenêtre autour du point, agrandie si besoin.
    SELECT n.id, n.geom INTO v_noeud, v_elem
    FROM desimper.hydro_noeuds n
    WHERE ST_Intersects(n.geom, v_centre)
    LIMIT 1;

    LOOP
        IF v_noeud IS NULL THEN
            v_elem := ST_Expand(v_centre, v_fenetre);
        END IF;

        -- 3. Cellules fines de la zone de calcul (lecture du COG limitée à son emprise)
        DROP TABLE IF EXISTS pg_temp.bv_cel;
        CREATE TEMP TABLE bv_cel AS
        SELECT px.id,
               CASE WHEN c.code IS NOT NULL
                     AND px.col + c.dc BETWEEN 0 AND g.ncols - 1
                    THEN px.id + c.dl * g.ncols + c.dc
               END AS down_id
        FROM desimper.raster_d8 t
        CROSS JOIN LATERAL desimper.hydro_pixels(ST_Clip(t.rast, 1, v_elem, true)) px
        LEFT JOIN desimper.hydro_codes_d8 c ON c.code = px.val::int
        WHERE t.rast && v_elem
          AND ST_Intersects(ST_ConvexHull(t.rast), v_elem);   -- évite les tuiles seulement voisines
        CREATE INDEX ON bv_cel (down_id);
        ANALYZE bv_cel;

        -- Point en mer, dans un plan d'eau masqué ou hors données
        IF NOT EXISTS (SELECT 1 FROM bv_cel WHERE id = v_depart) THEN
            DROP TABLE pg_temp.bv_cel;
            RAISE NOTICE 'Point hors des données (mer, plan d''eau masqué ou hors MNT)';
            RETURN NULL;
        END IF;

        -- 4. Remontée
        DROP TABLE IF EXISTS pg_temp.bv_amont_cel;
        CREATE TEMP TABLE bv_amont_cel AS
        WITH RECURSIVE amont(id) AS (
            SELECT v_depart
            UNION
            SELECT c.id FROM bv_cel c JOIN amont a ON c.down_id = a.id
        )
        SELECT id FROM amont;
        CREATE INDEX ON bv_amont_cel (id);

        -- 5. Polygone de la partie fine, par segments de ligne
        WITH cel AS (
            SELECT (id / g.ncols)::int AS lig, (id % g.ncols)::int AS col FROM bv_amont_cel
        ), segments AS (
            SELECT lig, min(col) AS c1, max(col) AS c2
            FROM (SELECT lig, col,
                         col - row_number() OVER (PARTITION BY lig ORDER BY col) AS grp
                  FROM cel) s
            GROUP BY lig, grp
        )
        SELECT ST_Union(ST_MakeEnvelope(
                   g.x0 + c1 * g.sx,       g.y0 + (lig + 1) * g.sy,
                   g.x0 + (c2 + 1) * g.sx, g.y0 + lig * g.sy,
                   g.srid))
        INTO v_partiel
        FROM segments;

        -- Dans un nœud : terminé. Hors nœud : le bassin doit être entièrement
        -- à l'intérieur de la fenêtre, sinon on l'agrandit.
        EXIT WHEN v_noeud IS NOT NULL;
        EXIT WHEN ST_XMin(v_partiel) > ST_XMin(v_elem) + abs(g.sx)
              AND ST_XMax(v_partiel) < ST_XMax(v_elem) - abs(g.sx)
              AND ST_YMin(v_partiel) > ST_YMin(v_elem) + abs(g.sx)
              AND ST_YMax(v_partiel) < ST_YMax(v_elem) - abs(g.sx);
        IF v_fenetre >= 4000 THEN
            RAISE NOTICE 'Bassin hors nœud plus grand que la fenêtre maximale : résultat tronqué';
            EXIT;
        END IF;
        v_fenetre := v_fenetre * 2;
    END LOOP;

    -- 6. Nœuds qui se jettent dans le bassin élémentaire en amont du point
    --    (aucun si le point est hors nœud : v_noeud est NULL)
    SELECT array_agg(m.id) INTO v_entrants
    FROM desimper.hydro_noeuds m
    WHERE m.ds = v_noeud
      AND ((m.entree IS NULL AND v_snap IS NOT NULL)                -- arrivée en tête
           OR m.entree IN (SELECT id FROM bv_amont_cel));           -- arrivée latérale

    -- 7. Union de couverture : partie fine + bassins amont reconstruits
    SELECT ST_SetSRID(ST_CoverageUnion(s.geo), g.srid) INTO v_res   -- ST_CoverageUnion perd le SRID
    FROM (
        SELECT ST_Segmentize(v_partiel, 1) AS geo
        UNION ALL
        SELECT e.geo
        FROM desimper.hydro_elements_amont(coalesce(v_entrants, '{}'::bigint[]), false) AS e(geo)
    ) s
    WHERE s.geo IS NOT NULL;

    DROP TABLE pg_temp.bv_cel;
    DROP TABLE pg_temp.bv_amont_cel;

    RETURN ST_Simplify(v_res, 0);   -- supprime les sommets alignés
END $$;


-- FUNCTION hydro_bassin_point(p_point geometry, p_rayon double precision)
COMMENT ON FUNCTION desimper.hydro_bassin_point(p_point geometry, p_rayon double precision) IS 'Bassin versant d''un point, recalé sur le réseau dans le rayon p_rayon (m) : remontée fine cellule par cellule dans son bassin élémentaire, unie aux bassins amont reconstruits.';


-- hydro_bassin_polygone(geometry, double precision)
CREATE FUNCTION desimper.hydro_bassin_polygone(p_poly geometry, p_simplifier double precision DEFAULT 0) RETURNS geometry
    LANGUAGE plpgsql
    AS $$
DECLARE
    g       desimper.hydro_grille%ROWTYPE;
    r       record;
    v_parts geometry[] := '{}';
    v_ids   bigint[];
    v_geo   geometry;
    v_zone  geometry;
    v_fen   double precision := 1000;
    v_res   geometry;
    v_t     timestamptz := clock_timestamp();
BEGIN
    SELECT * INTO g FROM desimper.hydro_grille;
    IF ST_SRID(p_poly) <> g.srid THEN
        p_poly := ST_Transform(p_poly, g.srid);
    END IF;
    p_poly := ST_MakeValid(p_poly);

    -- 1. Cellules du polygone et leur cellule aval
    DROP TABLE IF EXISTS pg_temp.bp_cel;
    CREATE TEMP TABLE bp_cel AS
    SELECT px.id, px.lig, px.col,
           CASE WHEN c.code IS NOT NULL
                 AND px.col + c.dc BETWEEN 0 AND g.ncols - 1
                THEN px.id + c.dl * g.ncols + c.dc
           END AS down_id
    FROM desimper.raster_d8 t
    CROSS JOIN LATERAL desimper.hydro_pixels(ST_Clip(t.rast, 1, p_poly, true)) px
    LEFT JOIN desimper.hydro_codes_d8 c ON c.code = px.val::int
    WHERE t.rast && p_poly
      AND ST_Intersects(ST_ConvexHull(t.rast), p_poly);
    CREATE INDEX ON bp_cel (id);
    RAISE NOTICE '[%] % cellules dans le polygone', clock_timestamp() - v_t, (SELECT count(*) FROM bp_cel);

    -- Polygone plus petit qu'une cellule, ou hors données : on se ramène à un point
    IF NOT EXISTS (SELECT 1 FROM bp_cel) THEN
        DROP TABLE pg_temp.bp_cel;
        v_res := ST_Union(p_poly, desimper.hydro_bassin_point(ST_PointOnSurface(p_poly), 0));
        RETURN CASE WHEN p_simplifier > 0
                    THEN ST_SimplifyPreserveTopology(v_res, p_simplifier) ELSE v_res END;
    END IF;

    -- 2. Exutoires : cellules dont l'aval sort du polygone, rattachées à leur nœud
    DROP TABLE IF EXISTS pg_temp.bp_exu;
    CREATE TEMP TABLE bp_exu AS
    SELECT e.id, n.id AS noeud,
           EXISTS (SELECT 1 FROM desimper.hydro_troncons t
                   WHERE t.id = n.id AND ST_DWithin(t.geom, e.pt, abs(g.sx) / 100)) AS sur_cours
    FROM (
        SELECT c.id,
               ST_SetSRID(ST_MakePoint(g.x0 + (c.col + 0.5) * g.sx,
                                       g.y0 + (c.lig + 0.5) * g.sy), g.srid) AS pt
        FROM bp_cel c
        WHERE c.down_id IS NULL
           OR NOT EXISTS (SELECT 1 FROM bp_cel d WHERE d.id = c.down_id)
    ) e
    LEFT JOIN LATERAL (
        SELECT n.id FROM desimper.hydro_noeuds n WHERE ST_Intersects(n.geom, e.pt) LIMIT 1
    ) n ON true;

    RAISE NOTICE '[%] % exutoires, dont % hors nœud, répartis dans % bassins élémentaires',
        clock_timestamp() - v_t,
        (SELECT count(*) FROM bp_exu),
        (SELECT count(*) FROM bp_exu WHERE noeud IS NULL),
        (SELECT count(DISTINCT noeud) FROM bp_exu WHERE noeud IS NOT NULL);

    -- 3. Une remontée par bassin élémentaire, depuis tous ses exutoires
    FOR r IN
        SELECT x.noeud, array_agg(x.id) AS ids, bool_or(x.sur_cours) AS sur_cours, n.geom
        FROM bp_exu x JOIN desimper.hydro_noeuds n ON n.id = x.noeud
        GROUP BY x.noeud, n.geom
    LOOP
        v_parts := v_parts || desimper.hydro_remontee(r.geom, r.noeud, r.ids, r.sur_cours);
    END LOOP;

    -- 4. Exutoires hors nœud : fenêtre autour du projet, agrandie si besoin
    SELECT array_agg(id) INTO v_ids FROM bp_exu WHERE noeud IS NULL;
    IF v_ids IS NOT NULL THEN
        LOOP
            v_zone := ST_Expand(ST_Envelope(p_poly), v_fen);
            v_geo  := desimper.hydro_remontee(v_zone, NULL, v_ids, false);
            EXIT WHEN v_geo IS NULL
                   OR (ST_XMin(v_geo) > ST_XMin(v_zone) + abs(g.sx)
                   AND ST_XMax(v_geo) < ST_XMax(v_zone) - abs(g.sx)
                   AND ST_YMin(v_geo) > ST_YMin(v_zone) + abs(g.sx)
                   AND ST_YMax(v_geo) < ST_YMax(v_zone) - abs(g.sx));
            IF v_fen >= 4000 THEN
                RAISE NOTICE 'Bassin hors nœud plus grand que la fenêtre maximale : résultat tronqué';
                EXIT;
            END IF;
            v_fen := v_fen * 2;
        END LOOP;
        v_parts := v_parts || v_geo;
    END IF;

    DROP TABLE pg_temp.bp_cel;
    DROP TABLE pg_temp.bp_exu;
    RAISE NOTICE '[%] remontées terminées, union finale', clock_timestamp() - v_t;

    -- 5. Union des bassins (ils peuvent se recouvrir) et du projet lui-même
    v_res := ST_Union(ARRAY(
                 SELECT ST_SetSRID(x, g.srid)             -- SRID homogène, par sécurité
                 FROM unnest(array_append(array_remove(v_parts, NULL), p_poly)) AS x));
    v_res := ST_Simplify(v_res, 0);
    RAISE NOTICE '[%] terminé', clock_timestamp() - v_t;
    RETURN CASE WHEN p_simplifier > 0
                THEN ST_SimplifyPreserveTopology(v_res, p_simplifier) ELSE v_res END;
END $$;


-- FUNCTION hydro_bassin_polygone(p_poly geometry, p_simplifier double precision)
COMMENT ON FUNCTION desimper.hydro_bassin_polygone(p_poly geometry, p_simplifier double precision) IS 'Bassin contributif d''un polygone de projet, polygone inclus : une remontée par bassin élémentaire, depuis tous les exutoires du polygone. Simplifié avec la tolérance p_simplifier (m).';


-- hydro_bassin_versant(geometry, double precision, double precision)
CREATE FUNCTION desimper.hydro_bassin_versant(p_points geometry, p_rayon double precision DEFAULT 0, p_simplifier double precision DEFAULT 0) RETURNS geometry
    LANGUAGE sql
    AS $$
    SELECT CASE WHEN p_simplifier > 0
                THEN ST_SimplifyPreserveTopology(u, p_simplifier)
                ELSE u END
    FROM (SELECT ST_Union(desimper.hydro_bassin_point(d.geom, p_rayon)) AS u
          FROM ST_Dump(p_points) d) s
$$;


-- FUNCTION hydro_bassin_versant(p_points geometry, p_rayon double precision, p_simplifier double precision)
COMMENT ON FUNCTION desimper.hydro_bassin_versant(p_points geometry, p_rayon double precision, p_simplifier double precision) IS 'Bassin versant unique d''un point ou d''un multipoint, simplifié avec la tolérance p_simplifier (m).';


-- hydro_bassins_par_point(geometry, double precision)
CREATE FUNCTION desimper.hydro_bassins_par_point(p_points geometry, p_rayon double precision DEFAULT 0) RETURNS TABLE(num integer, geom geometry)
    LANGUAGE sql
    AS $$
    SELECT coalesce(d.path[1], 1), desimper.hydro_bassin_point(d.geom, p_rayon)
    FROM ST_Dump(p_points) d
$$;


-- FUNCTION hydro_bassins_par_point(p_points geometry, p_rayon double precision)
COMMENT ON FUNCTION desimper.hydro_bassins_par_point(p_points geometry, p_rayon double precision) IS 'Un bassin versant par point d''un multipoint.';


-- hydro_echanges_surfaces(text[], geometry[])
CREATE FUNCTION desimper.hydro_echanges_surfaces(p_ids text[], p_geoms geometry[]) RETURNS TABLE(source text, cible text, passage integer, surface_m2 double precision, nb_cellules integer, geom geometry)
    LANGUAGE plpgsql
    SET enable_hashjoin TO 'off'
    SET enable_mergejoin TO 'off'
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


-- FUNCTION hydro_echanges_surfaces(p_ids text[], p_geoms geometry[])
COMMENT ON FUNCTION desimper.hydro_echanges_surfaces(p_ids text[], p_geoms geometry[]) IS 'Échanges d''eau entre des surfaces, d''après les directions D8 (raster_d8) : pour chaque surface source, les surfaces cibles vers lesquelles son eau s''écoule (''extérieur'' si elle sort de toutes les surfaces), avec un passage par groupe de cellules de sortie contiguës (numérotés par surface drainée décroissante), la surface drainée par ce passage (m²), son nombre de cellules de sortie et leurs points.
Une cellule commune à plusieurs surfaces n''est gardée que dans la première de la liste.
Utilisée seulement par la méthode echanges de desimper.calculer_vigilance_bv_ouvrage().';


-- hydro_elements_amont(bigint[], boolean)
CREATE FUNCTION desimper.hydro_elements_amont(p_departs bigint[], p_ouvrir boolean) RETURNS SETOF geometry
    LANGUAGE sql STABLE
    AS $$
    WITH RECURSIVE amont(id, arret) AS (
        SELECT n.id, (n.precalc AND NOT p_ouvrir)
        FROM desimper.hydro_noeuds n
        WHERE n.id = ANY (p_departs)
        UNION
        SELECT m.id, m.precalc
        FROM desimper.hydro_noeuds m
        JOIN amont a ON m.ds = a.id
        WHERE NOT a.arret
    )
    SELECT CASE WHEN a.arret THEN b.geom ELSE n.geom END
    FROM amont a
    JOIN desimper.hydro_noeuds n ON n.id = a.id
    LEFT JOIN desimper.hydro_bv_amont b ON b.id = a.id
$$;


-- FUNCTION hydro_elements_amont(p_departs bigint[], p_ouvrir boolean)
COMMENT ON FUNCTION desimper.hydro_elements_amont(p_departs bigint[], p_ouvrir boolean) IS 'Morceaux du bassin amont d''un ensemble de nœuds : polygone élémentaire des nœuds non précalculés, bassin amont stocké des nœuds précalculés (où la remontée s''arrête). p_ouvrir = true développe toujours les nœuds de départ.';


-- hydro_fleches_ecoulement(geometry, double precision)
CREATE FUNCTION desimper.hydro_fleches_ecoulement(p_poly geometry, p_pas double precision DEFAULT 5) RETURNS TABLE(geom geometry, angle double precision, coherence double precision, nb_cellules integer)
    LANGUAGE sql STABLE
    AS $$
    WITH g AS (
        SELECT gr.*, greatest(1, round(p_pas / abs(gr.sx)))::int AS k FROM desimper.hydro_grille gr
    ), z AS (
        SELECT CASE WHEN ST_SRID(p_poly) = g.srid THEN p_poly
                    ELSE ST_Transform(p_poly, g.srid) END AS poly
        FROM g
    ), cel AS (
        SELECT px.lig, px.col,
               c.dc / sqrt(c.dl^2 + c.dc^2)  AS vx,     -- vers l'est
               -c.dl / sqrt(c.dl^2 + c.dc^2) AS vy      -- vers le nord
        FROM z
        CROSS JOIN desimper.raster_d8 t
        CROSS JOIN LATERAL desimper.hydro_pixels(ST_Clip(t.rast, 1, z.poly, true)) px
        JOIN desimper.hydro_codes_d8 c ON c.code = px.val::int
        WHERE t.rast && z.poly
          AND ST_Intersects(ST_ConvexHull(t.rast), z.poly)
    ), m AS (
        SELECT cel.lig / g.k AS bl, cel.col / g.k AS bc,
               sum(cel.vx) AS ux, sum(cel.vy) AS uy, count(*) AS n
        FROM cel CROSS JOIN g
        GROUP BY 1, 2
    )
    SELECT ST_SetSRID(ST_MakePoint(g.x0 + (m.bc + 0.5) * g.k * g.sx,
                                   g.y0 + (m.bl + 0.5) * g.k * g.sy), g.srid),
           mod((degrees(atan2(m.ux, m.uy)) + 360)::numeric, 360)::double precision,
           sqrt(m.ux ^ 2 + m.uy ^ 2) / m.n,
           m.n::int
    FROM m CROSS JOIN g
    WHERE m.n >= g.k * g.k / 4.0            -- ignore les mailles à peine entamées
$$;


-- FUNCTION hydro_fleches_ecoulement(p_poly geometry, p_pas double precision)
COMMENT ON FUNCTION desimper.hydro_fleches_ecoulement(p_poly geometry, p_pas double precision) IS 'Flèches d''écoulement d''un polygone : direction moyenne de l''écoulement D8 (angle en degrés depuis le nord, sens horaire) et cohérence des directions, par maille de p_pas mètres.';


-- hydro_lignes_ecoulement(geometry, double precision, double precision)
CREATE FUNCTION desimper.hydro_lignes_ecoulement(p_poly geometry, p_espacement double precision DEFAULT 10, p_marge double precision DEFAULT 50) RETURNS TABLE(depart bigint, geom geometry, longueur double precision)
    LANGUAGE sql STABLE
    AS $$
    WITH RECURSIVE g AS (
        SELECT gr.*, greatest(1, round(p_espacement / abs(gr.sx)))::int AS k FROM desimper.hydro_grille gr
    ), z AS (
        SELECT CASE WHEN ST_SRID(p_poly) = g.srid THEN p_poly
                    ELSE ST_Transform(p_poly, g.srid) END AS poly
        FROM g
    ), zone AS (
        SELECT z.poly, ST_Buffer(z.poly, p_marge) AS zp FROM z
    ), cel AS (
        SELECT px.id, px.lig, px.col,
               CASE WHEN c.code IS NOT NULL
                     AND px.col + c.dc BETWEEN 0 AND g.ncols - 1
                    THEN px.id + c.dl * g.ncols + c.dc
               END AS down_id,
               ST_Intersects(zone.poly,
                   ST_SetSRID(ST_MakePoint(g.x0 + (px.col + 0.5) * g.sx,
                                           g.y0 + (px.lig + 0.5) * g.sy), g.srid)) AS dedans
        FROM zone
        CROSS JOIN g
        CROSS JOIN desimper.raster_d8 t
        CROSS JOIN LATERAL desimper.hydro_pixels(ST_Clip(t.rast, 1, zone.zp, true)) px
        LEFT JOIN desimper.hydro_codes_d8 c ON c.code = px.val::int
        WHERE t.rast && zone.zp
          AND ST_Intersects(ST_ConvexHull(t.rast), zone.zp)
    ), germes AS (
        SELECT cel.id FROM cel CROSS JOIN g
        WHERE cel.dedans AND cel.lig % g.k = 0 AND cel.col % g.k = 0
    ), chemin(depart, id, etape) AS (
        SELECT id, id, 0 FROM germes
        UNION ALL
        SELECT ch.depart, c.down_id, ch.etape + 1
        FROM chemin ch JOIN cel c ON c.id = ch.id     -- s'arrête en sortant de la zone
        WHERE c.down_id IS NOT NULL AND ch.etape < 20000
    ), pts AS (
        SELECT ch.depart, ch.etape,
               ST_SetSRID(ST_MakePoint(g.x0 + ((ch.id % g.ncols) + 0.5) * g.sx,
                                       g.y0 + ((ch.id / g.ncols) + 0.5) * g.sy), g.srid) AS pt
        FROM chemin ch CROSS JOIN g
    )
    SELECT depart, l, ST_Length(l)
    FROM (SELECT depart, ST_MakeLine(pt ORDER BY etape) AS l
          FROM pts GROUP BY depart HAVING count(*) > 1) s
$$;


-- FUNCTION hydro_lignes_ecoulement(p_poly geometry, p_espacement double precision, p_marge double precision)
COMMENT ON FUNCTION desimper.hydro_lignes_ecoulement(p_poly geometry, p_espacement double precision, p_marge double precision) IS 'Lignes d''écoulement tracées de cellule en cellule depuis des départs espacés de p_espacement mètres dans le polygone, jusqu''à la sortie du polygone élargi de p_marge mètres.';


-- hydro_pente(geometry, text, text, double precision)
CREATE FUNCTION desimper.hydro_pente(p_poly geometry, schema_mnt text, table_mnt text, p_centile double precision DEFAULT 0.9) RETURNS double precision
    LANGUAGE plpgsql STABLE
    AS $_$
DECLARE
    -- ST_Slope needs the 8 neighbours of a pixel: the DEM is read a little beyond the polygon,
    -- otherwise the pixels along its edge would have no slope
    marge_m constant double precision := 2;
    zone_lecture geometry;
    -- DEM around the polygon, its slope (in %), and the slope inside the polygon only
    mnt_zone raster;
    pente_zone raster;
    pente_polygone raster;
BEGIN

    IF p_poly IS NULL OR ST_IsEmpty(p_poly) THEN
        RETURN NULL;
    END IF;

    zone_lecture = ST_Buffer(p_poly, marge_m);

    -- Clip the DEM tiles intersecting the reading zone and merge them
    EXECUTE format(
        'SELECT ST_Union(ST_Clip(t.rast, 1, $1, true))
        FROM %I.%I AS t
        WHERE t.rast && $1
        AND ST_Intersects(ST_ConvexHull(t.rast), $1)',
        schema_mnt, table_mnt
    )
    INTO mnt_zone
    USING zone_lecture;

    -- No DEM under the polygon
    IF mnt_zone IS NULL THEN
        RETURN NULL;
    END IF;

    -- Slope of every pixel, in percent. The DEM is in metres in EPSG:2154:
    -- horizontal and vertical units are the same, so the scale is 1.
    pente_zone = ST_Slope(mnt_zone, 1, '32BF', 'PERCENT', 1.0, false);

    -- Percentile of the slopes of the pixels whose centre is inside the polygon (nodata excluded).
    -- Not the mean: it dilutes a steep part of the polygon (half at 10 %, half at 0 % gives 5 %),
    -- whereas the steep part is the problem for a storage surface.
    -- Not the maximum: a single pixel on a kerb, a low wall or a building edge has a very steep
    -- slope in a 1 m DEM. With the 90th percentile, a slope must cover at least 10 % of the
    -- polygon to be taken into account. p_centile = 1 gives the maximum.
    pente_polygone = ST_Clip(pente_zone, 1, p_poly, true);
    -- ST_Count first: ST_Quantile fails on a raster without any valid pixel
    IF pente_polygone IS NOT NULL AND ST_Count(pente_polygone, 1, true) > 0 THEN
        RETURN ST_Quantile(pente_polygone, 1, true, p_centile);
    END IF;

    -- Polygon smaller than a pixel: no pixel centre inside it,
    -- use the slope of the pixel under a point inside the polygon
    RETURN ST_Value(pente_zone, 1, ST_PointOnSurface(p_poly));

END;
$_$;


-- FUNCTION hydro_pente(p_poly geometry, schema_mnt text, table_mnt text, p_centile double precision)
COMMENT ON FUNCTION desimper.hydro_pente(p_poly geometry, schema_mnt text, table_mnt text, p_centile double precision) IS 'Renvoie la pente (en %) sous un polygone : le centile p_centile (0.9 par défaut) des pentes des pixels du polygone, calculées avec ST_Slope sur le MNT de la table schema_mnt.table_mnt passée en paramètre.
Le centile 90 plutôt que la moyenne, qui diluerait une partie pentue du polygone, ou que le maximum, sensible aux pixels isolés : une pente doit couvrir au moins 10 % du polygone pour être prise en compte. p_centile = 1 donne le maximum.
Le MNT est lu avec une marge de 2 m autour du polygone, pour que la pente des pixels du bord soit calculée avec leurs voisins.
Si le polygone est plus petit qu''un pixel, renvoie la pente du pixel situé sous un point intérieur au polygone.
Renvoie NULL s''il n''y a pas de MNT sous le polygone.';


-- hydro_pixels(raster)
CREATE FUNCTION desimper.hydro_pixels(r raster) RETURNS TABLE(id bigint, lig integer, col integer, val double precision)
    LANGUAGE plpgsql STABLE
    AS $$
DECLARE
    g      desimper.hydro_grille%ROWTYPE;
    v_lig0 int;
    v_col0 int;
BEGIN
    IF r IS NULL THEN
        RETURN;
    END IF;
    SELECT * INTO g FROM desimper.hydro_grille;
    v_lig0 := round((ST_UpperLeftY(r) - g.y0) / g.sy);
    v_col0 := round((ST_UpperLeftX(r) - g.x0) / g.sx);
    RETURN QUERY
    SELECT (v_lig0 + p.y - 1)::bigint * g.ncols + (v_col0 + p.x - 1),
           v_lig0 + p.y - 1,
           v_col0 + p.x - 1,
           p.val
    FROM ST_PixelAsCentroids(r, 1, true) p;
END $$;


-- FUNCTION hydro_pixels(r raster)
COMMENT ON FUNCTION desimper.hydro_pixels(r raster) IS 'Pixels d''une tuile (ou d''un extrait de tuile) du raster D8, avec leur identifiant global de cellule (lig * ncols + col), leur ligne, leur colonne et leur valeur.';


-- hydro_remontee(geometry, bigint, bigint[], boolean)
CREATE FUNCTION desimper.hydro_remontee(p_zone geometry, p_noeud bigint, p_departs bigint[], p_sur_cours boolean) RETURNS geometry
    LANGUAGE plpgsql
    SET enable_hashjoin TO 'off'
    SET enable_mergejoin TO 'off'
    AS $$
DECLARE
    g          desimper.hydro_grille%ROWTYPE;
    v_partiel  geometry;
    v_entrants bigint[];
    v_res      geometry;
    v_t        timestamptz := clock_timestamp();
    v_n        bigint;
BEGIN
    SELECT * INTO g FROM desimper.hydro_grille;
    RAISE NOTICE '  remontée : nœud %, % départs, zone de % km²',
        coalesce(p_noeud::text, 'aucun (fenêtre)'), cardinality(p_departs),
        round((ST_Area(p_zone) / 1e6)::numeric, 2);

    DROP TABLE IF EXISTS pg_temp.rm_cel;
    CREATE TEMP TABLE rm_cel AS
    SELECT px.id,
           CASE WHEN c.code IS NOT NULL
                 AND px.col + c.dc BETWEEN 0 AND g.ncols - 1
                THEN px.id + c.dl * g.ncols + c.dc
           END AS down_id
    FROM desimper.raster_d8 t
    CROSS JOIN LATERAL desimper.hydro_pixels(ST_Clip(t.rast, 1, p_zone, true)) px
    LEFT JOIN desimper.hydro_codes_d8 c ON c.code = px.val::int
    WHERE t.rast && p_zone
      AND ST_Intersects(ST_ConvexHull(t.rast), p_zone);
    CREATE INDEX ON rm_cel (down_id);
    ANALYZE rm_cel;
    SELECT count(*) INTO v_n FROM rm_cel;
    RAISE NOTICE '  [%] % cellules lues', clock_timestamp() - v_t, v_n;

    DROP TABLE IF EXISTS pg_temp.rm_amont;
    CREATE TEMP TABLE rm_amont AS
    WITH RECURSIVE amont(id) AS (
        SELECT unnest(p_departs)
        UNION
        SELECT c.id FROM rm_cel c JOIN amont a ON c.down_id = a.id
    )
    SELECT id FROM amont;
    CREATE INDEX ON rm_amont (id);
    SELECT count(*) INTO v_n FROM rm_amont;
    RAISE NOTICE '  [%] % cellules en amont', clock_timestamp() - v_t, v_n;

    WITH cel AS (
        SELECT (id / g.ncols)::int AS lig, (id % g.ncols)::int AS col FROM rm_amont
    ), segments AS (
        SELECT lig, min(col) AS c1, max(col) AS c2
        FROM (SELECT lig, col,
                     col - row_number() OVER (PARTITION BY lig ORDER BY col) AS grp
              FROM cel) s
        GROUP BY lig, grp
    )
    SELECT ST_Union(ST_MakeEnvelope(
               g.x0 + c1 * g.sx,       g.y0 + (lig + 1) * g.sy,
               g.x0 + (c2 + 1) * g.sx, g.y0 + lig * g.sy,
               g.srid))
    INTO v_partiel
    FROM segments;
    RAISE NOTICE '  [%] partie fine vectorisée (% sommets)', clock_timestamp() - v_t, ST_NPoints(v_partiel);

    IF p_noeud IS NOT NULL THEN
        SELECT array_agg(m.id) INTO v_entrants
        FROM desimper.hydro_noeuds m
        WHERE m.ds = p_noeud
          AND ((m.entree IS NULL AND p_sur_cours)
               OR m.entree IN (SELECT id FROM rm_amont));
    END IF;
    RAISE NOTICE '  [%] % nœuds amont à ajouter', clock_timestamp() - v_t, coalesce(cardinality(v_entrants), 0);

    SELECT ST_SetSRID(ST_CoverageUnion(s.geo), g.srid) INTO v_res   -- ST_CoverageUnion perd le SRID
    FROM (
        SELECT ST_Segmentize(v_partiel, 1) AS geo
        UNION ALL
        SELECT e.geo
        FROM desimper.hydro_elements_amont(coalesce(v_entrants, '{}'::bigint[]), false) AS e(geo)
    ) s
    WHERE s.geo IS NOT NULL;

    RAISE NOTICE '  [%] union terminée (% sommets)', clock_timestamp() - v_t, ST_NPoints(v_res);

    DROP TABLE pg_temp.rm_cel;
    DROP TABLE pg_temp.rm_amont;
    RETURN v_res;
END $$;


-- FUNCTION hydro_remontee(p_zone geometry, p_noeud bigint, p_departs bigint[], p_sur_cours boolean)
COMMENT ON FUNCTION desimper.hydro_remontee(p_zone geometry, p_noeud bigint, p_departs bigint[], p_sur_cours boolean) IS 'Remontée multi-départs dans une zone (un nœud, ou une fenêtre hors nœud), unie aux bassins amont des nœuds qui s''y jettent.';


-- import_data_from_temporary_tables(text, text, text, text, text, text)
CREATE FUNCTION desimper.import_data_from_temporary_tables(temp_schema text, temp_table text, label_field text, value_field text, unique_id_field text, code_context text) RETURNS json
    LANGUAGE plpgsql
    AS $_$
DECLARE
    target_schema text;
    target_table text;
    expected_type text;
    invalid_number integer;
    invalid_details text;
BEGIN

    -- Get the target table, schema and expected value type from the context list
    EXECUTE format(
        $SQL$
            SELECT nom_schema, nom_table, type_valeur
            FROM desimper.liste_contextes
            WHERE code = %1$L
        $SQL$,
        code_context
    )
    INTO target_schema, target_table, expected_type;

    -- Check if target table exist
    IF target_table IS NULL THEN
        RETURN json_build_object(
            'status', 'error',
            'message', format('Aucune table cible pour le contexte %s', code_context)
        );
    END IF;

    -- Check if data type is the one expected
    EXECUTE format(
        $SQL$
            -- Get invalid values
            WITH invalid_values AS (
                SELECT %3$I::text AS id_object, %4$I::text AS value
                FROM %1$I.%2$I
                WHERE NOT desimper.is_given_type(%4$I::text, %5$L)
            )
            SELECT
                -- Number of invalid values
                (SELECT count(*) FROM invalid_values),
                -- List of invalid values
                (
                    SELECT string_agg('L''objet ' || id_object || ' a la valeur "' || coalesce(value, 'NULL') || '"', E'\n' ORDER BY id_object)
                    FROM (SELECT * FROM invalid_values ORDER BY id_object LIMIT 10) AS extract
                )
        $SQL$,
        temp_schema,
        temp_table,
        unique_id_field,
        value_field,
        expected_type
    )
    INTO invalid_number, invalid_details;

    -- Return error if there are invalid values
    IF invalid_number > 0 THEN
        IF invalid_number > 10 THEN
            invalid_details := invalid_details || format(', … (%s autres)', invalid_number - 10);
        END IF;
        RETURN json_build_object(
            'status', 'error',
            'message', format(
                'Les valeurs du champ %s doivent être de type %s pour le contexte %s',
                value_field, expected_type, code_context
            ),
            'data', json_build_object(
                'number', invalid_number,
                'details', invalid_details
            )
        );
    END IF;

    -- Drop table before creating a new one
    EXECUTE format(
        'DROP TABLE IF EXISTS %1$I.%2$I CASCADE',
        target_schema,
        target_table
    );

    -- Create new table
    EXECUTE format(
        $SQL$
            CREATE TABLE %1$I.%2$I (
                id integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
                unique_object_id text NOT NULL,
                geom geometry(MultiPolygon,2154) NOT NULL,
                fk_code_liste_contextes text,
                CONSTRAINT fk_code_liste_contextes FOREIGN KEY (fk_code_liste_contextes) REFERENCES desimper.liste_contextes(code),
                libelle text,
                valeur text
            )
        $SQL$,
        target_schema,
        target_table
    );    
    -- Comment on table
    -- example :
    -- id | unique_object_id | geom | fk_code_liste_contextes | libelle   | valeur
    -- 1  | 1 | MULTIPOLYGON(...)   | 'BAI' | 'Pas de site de baignade'   | 0
    -- 2  | 1 | MULTIPOLYGON(...)   | 'BAI' | 'Pas de site de baignade'   | 0
    -- 3  | 2 | MULTIPOLYGON(...)   | 'BAI' | 'Site de baignade à l'aval' | 2
    EXECUTE format(
        $SQL$
            COMMENT ON TABLE %1$I.%2$I IS %3$L;
            COMMENT ON COLUMN %1$I.%2$I.id IS 'Identifiant automatique de l''objet';
            COMMENT ON COLUMN %1$I.%2$I.unique_object_id IS 'Identifiant unique de l''objet avant la subdivision';
            COMMENT ON COLUMN %1$I.%2$I.geom IS 'Geométrie';
            COMMENT ON COLUMN %1$I.%2$I.fk_code_liste_contextes IS 'Référence le code du contexte dans la liste des contextes';
            COMMENT ON COLUMN %1$I.%2$I.libelle IS 'Libellé';
            COMMENT ON COLUMN %1$I.%2$I.valeur IS 'Valeur';
        $SQL$,
        target_schema,
        target_table,
        format('Table contenant les données pour le contexte %s', code_context)
    );

    -- Indexes : 
    -- on foreign key
    EXECUTE format(
        $SQL$
            CREATE INDEX ON %1$I.%2$I (fk_code_liste_contextes);
        $SQL$,
        target_schema,
        target_table
    );
    --on geom
    EXECUTE format(
        $SQL$
            CREATE INDEX ON %1$I.%2$I USING GIST (geom);
        $SQL$,
        target_schema,
        target_table
    );

    -- View for layer display in QGIS
    EXECUTE format(
        $SQL$
            CREATE VIEW %1$I.%2$I AS
            SELECT 
                row_number() OVER ()::integer AS id, 
                unique_object_id, ST_Union(geom) AS geom, 
                fk_code_liste_contextes, libelle, valeur
            FROM %3$I.%4$I
            GROUP BY unique_object_id, fk_code_liste_contextes, libelle, valeur
        $SQL$,
        target_schema,
        concat('v_', target_table),
        target_schema,
        target_table
    );

    -- Divide the geometries and insert data
    EXECUTE format(
        $SQL$
            INSERT INTO %1$I.%2$I (unique_object_id, geom, fk_code_liste_contextes, libelle, valeur)
            SELECT %8$I, ST_Multi(ST_Subdivide(ST_CollectionExtract(ST_MakeValid(geom), 3))), %3$L, %4$I, %5$I
            FROM %6$I.%7$I
        $SQL$,
        target_schema,
        target_table,
        code_context,
        label_field,
        value_field,
        temp_schema,
        temp_table,
        unique_id_field
    );

    RETURN json_build_object(
            'status', 'success',
            'message', 'ok'
        );

END;
$_$;


-- FUNCTION import_data_from_temporary_tables(temp_schema text, temp_table text, label_field text, value_field text, unique_id_field text, code_context text)
COMMENT ON FUNCTION desimper.import_data_from_temporary_tables(temp_schema text, temp_table text, label_field text, value_field text, unique_id_field text, code_context text) IS 'Import data from temporary tables into schema and table defined in desimper.liste_contextes';


-- is_given_type(text, text)
CREATE FUNCTION desimper.is_given_type(s text, t text) RETURNS boolean
    LANGUAGE plpgsql
    AS $$
BEGIN
    -- Avoid to test empty strings
    s = Nullif(s, '');
    IF s IS NULL THEN
        return true;
    END IF;

    -- The expected type comes from user filled data, normalize it
    -- otherwise 'Integer' or 'integer ' would silently fall into the ELSE branch
    t = lower(btrim(t));

    -- Test to cast the string to the given type
    IF t = 'date' THEN
        PERFORM s::date;
        RETURN true;
    ELSIF t = 'time' THEN
        PERFORM s::time;
        RETURN true;
    ELSIF t = 'timestamp' THEN
        PERFORM CAST(s AS timestamp);
        RETURN true;
    ELSIF t = 'integer' THEN
        PERFORM s::integer;
        RETURN true;
    ELSIF t = 'real' THEN
        PERFORM s::real;
        RETURN true;
    ELSIF t = 'text' THEN
        PERFORM s::text;
        RETURN true;
    ELSIF t = 'boolean' THEN
        PERFORM s::boolean;
        RETURN true;
    ELSIF t = 'uuid' THEN
        PERFORM s::uuid;
        RETURN true;
    ELSIF t = 'wkt' THEN
        PERFORM (ST_GeomFromText(s))::geometry;
        RETURN true;
    ELSE
        -- Unsupported type: consider the value as invalid
        -- Prevent silent errors when the user enters a wrong type
        RETURN false;
    END IF;
EXCEPTION WHEN others THEN
    return false;
END;
$$;


-- FUNCTION is_given_type(s text, t text)
COMMENT ON FUNCTION desimper.is_given_type(s text, t text) IS ' Teste si la valeur d''un champ correspond au type donné. 
Retourne vrai s''il est possible de caster la valeur dans le type donné attendu.
Valeurs vides et NULL sont toujours considérées valides. 
Si le type n''est pas supporté, la valeur est considérée invalide.';


-- lire_coef_concentration(integer)
CREATE FUNCTION desimper.lire_coef_concentration(id_surface integer) RETURNS json
    LANGUAGE plpgsql
    AS $$
DECLARE
    seuil_coef_concentration constant numeric := 4;
    coef_concentration_max numeric;
    surface record;
BEGIN

    -- Remove the previous point of the surface (also when there is no point anymore)
    DELETE FROM desimper.vigilance AS v
    WHERE v.fk_id_surface = id_surface
    AND v.fk_vigilance = 'COEF_CONCENTRATION';

    -- The coefficient is the same for every return period (see compute_storage_height()):
    -- MAX only gives one value
    SELECT MAX(r.coef_concentration)
    INTO coef_concentration_max
    FROM desimper.resultats_pluie_surface_stockage AS r
    WHERE r.fk_id_surface_stockage = id_surface;

    IF coef_concentration_max IS NULL OR coef_concentration_max <= seuil_coef_concentration THEN
        RETURN json_build_object(
            'status', 'success',
            'message', 'ok',
            'coef_concentration', coef_concentration_max
        );
    END IF;

    SELECT sp.geom, sp.login, sp.fk_id_variante
    INTO surface
    FROM desimper.surfaces_projet AS sp
    WHERE sp.id = id_surface;

    -- The surface is being deleted (its results are deleted by ON DELETE CASCADE)
    IF NOT FOUND THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'La surface passée en paramètre n''existe pas'
        );
    END IF;

    INSERT INTO desimper.vigilance (fk_id_surface, fk_id_variante, fk_vigilance, valeur, geom, login)
    VALUES (
        id_surface,
        surface.fk_id_variante,
        'COEF_CONCENTRATION',
        coef_concentration_max,
        ST_Multi(ST_PointOnSurface(surface.geom)),
        surface.login
    );

    RETURN json_build_object(
        'status', 'success',
        'message', 'ok',
        'coef_concentration', coef_concentration_max
    );

END;
$$;


-- FUNCTION lire_coef_concentration(id_surface integer)
COMMENT ON FUNCTION desimper.lire_coef_concentration(id_surface integer) IS 'Lit le coefficient de concentration d''une surface de stockage dans resultats_pluie_surface_stockage, et recalcule son point de vigilance COEF_CONCENTRATION : un point est créé si le coefficient dépasse 4.
Le point précédent de la surface est supprimé.';


-- set_variantes_etat_initial()
CREATE FUNCTION desimper.set_variantes_etat_initial() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN

    IF TG_OP = 'UPDATE' AND NEW.fk_id_projet = OLD.fk_id_projet THEN
        -- The value is set at creation and cannot be changed afterwards,
        -- unless the variant is moved to another project
        NEW.etat_initial = OLD.etat_initial;
    ELSE
        -- The variant is the initial state if its project does not have one yet
        NEW.etat_initial = NOT EXISTS (
            SELECT 1
            FROM desimper.variantes AS v
            WHERE v.fk_id_projet = NEW.fk_id_projet
            AND v.etat_initial
            AND v.id IS DISTINCT FROM NEW.id
        );
    END IF;

    -- The initial-state variant always has the same label, whatever the client sent
    IF NEW.etat_initial THEN
        NEW.libelle = 'État initial';
    END IF;

    RETURN NEW;
END;
$$;


-- FUNCTION set_variantes_etat_initial()
COMMENT ON FUNCTION desimper.set_variantes_etat_initial() IS 'Fonction trigger calculant le champ etat_initial des variantes : vrai si le projet n''a pas encore de variante représentant son état initial, faux sinon.
La valeur envoyée par le client est ignorée. Elle n''est plus modifiée après la création, sauf si la variante change de projet.
Le libellé de la variante représentant l''état initial est forcé à "État initial".';


-- trg_after_projet_insert_or_update()
CREATE FUNCTION desimper.trg_after_projet_insert_or_update() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN

    -- Do nothing if the geometry has not changed
    IF TG_OP = 'INSERT' OR NOT ST_Equals(NEW.geom, OLD.geom) THEN
        -- Fill the contextes_projets table
        PERFORM desimper.fill_contextes_projets(NEW.id);

        IF TG_OP = 'UPDATE' THEN
            -- The automatic watershed is not valid anymore
            -- The corrected one is kept
            DELETE FROM desimper.bassins_versants
            WHERE fk_id_projet = NEW.id
            AND NOT corrige;

            -- The flow arrows and lines are not valid anymore
            DELETE FROM desimper.fleches_ecoulement
            WHERE fk_id_projet = NEW.id;

            DELETE FROM desimper.lignes_ecoulement
            WHERE fk_id_projet = NEW.id;
        END IF;

        -- TO DO
        -- Check if surface are fitting in the new project geom...

    END IF;

    RETURN NEW;

END;
$$;


-- FUNCTION trg_after_projet_insert_or_update()
COMMENT ON FUNCTION desimper.trg_after_projet_insert_or_update() IS 'Fonction trigger permettant de mettre à jour les tables de données métier en lien avec le projet.
Appelle desimper.fill_contextes_projets() avec l''identifiant du projet.
Supprime le bassin versant automatique du projet (le bassin versant corrigé est conservé), ainsi que ses flèches et lignes d''écoulement.
Ne fait rien si la géométrie du projet n''a pas changé.';


-- trg_after_refresh_bassins_apport()
CREATE FUNCTION desimper.trg_after_refresh_bassins_apport() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    -- "bassins_apport" whose active surfaces must be recomputed
    bassins integer[] := '{}';
    -- Storage surfaces whose height to store must be recomputed
    stockages integer[] := '{}';
    id_bassin integer;
    id_stockage integer;
BEGIN

    IF TG_TABLE_NAME = 'bassins_apport' THEN
        IF TG_OP = 'INSERT' THEN
            bassins = ARRAY[NEW.id];
        ELSIF TG_OP = 'UPDATE' THEN
            IF NOT ST_Equals(NEW.geom, OLD.geom) OR NEW.fk_id_surface <> OLD.fk_id_surface THEN
                bassins = ARRAY[NEW.id];
                -- The previous storage surface loses this "bassin_apport"
                stockages = ARRAY[OLD.fk_id_surface];
            END IF;
        ELSE
            -- DELETE: recompute the storage surface with its remaining "bassins_apport"
            stockages = ARRAY[OLD.fk_id_surface];
        END IF;

    ELSIF TG_TABLE_NAME = 'bassins_apport_externes' THEN
        -- No active surface to fill: an external "bassin d'apport" carries its own coating,
        -- only the height to store of its storage surface must be recomputed.
        -- Do nothing if neither the geometry, the storage surface nor the coating has changed
        IF TG_OP = 'UPDATE'
            AND ST_Equals(NEW.geom, OLD.geom)
            AND NEW.fk_id_surface = OLD.fk_id_surface
            AND NEW.fk_revetements = OLD.fk_revetements
        THEN
            RETURN NULL;
        END IF;

        IF TG_OP IN ('INSERT', 'UPDATE') THEN
            stockages = stockages || NEW.fk_id_surface;
        END IF;
        IF TG_OP IN ('UPDATE', 'DELETE') THEN
            -- The previous storage surface loses this external "bassin d'apport"
            -- (when it is deleted itself, compute_storage_height() only returns an error)
            stockages = stockages || OLD.fk_id_surface;
        END IF;

    ELSIF TG_TABLE_NAME = 'surfaces_projet' THEN
        -- Do nothing if neither the geometry, the variant nor the pavement has changed
        IF TG_OP = 'UPDATE'
            AND ST_Equals(NEW.geom, OLD.geom)
            AND NEW.fk_id_variante = OLD.fk_id_variante
            AND NEW.fk_revetements = OLD.fk_revetements
        THEN
            RETURN NULL;
        END IF;

        IF TG_OP IN ('INSERT', 'UPDATE') THEN
            -- "bassins_apport" intersecting the new geometry, in the new variant
            bassins = bassins || ARRAY(
                SELECT ba.id
                FROM desimper.bassins_apport AS ba
                JOIN desimper.surfaces_projet AS stockage ON stockage.id = ba.fk_id_surface
                WHERE stockage.fk_id_variante = NEW.fk_id_variante
                AND ST_Intersects(ba.geom, NEW.geom)
            );
            -- The surface is itself a storage surface: its area may have changed
            stockages = stockages || ARRAY(
                SELECT ba.fk_id_surface
                FROM desimper.bassins_apport AS ba
                WHERE ba.fk_id_surface = NEW.id
                UNION
                SELECT bae.fk_id_surface
                FROM desimper.bassins_apport_externes AS bae
                WHERE bae.fk_id_surface = NEW.id
            );
        END IF;

        IF TG_OP IN ('UPDATE', 'DELETE') THEN
            -- "bassins_apport" intersecting the old geometry, in the old variant
            bassins = bassins || ARRAY(
                SELECT ba.id
                FROM desimper.bassins_apport AS ba
                JOIN desimper.surfaces_projet AS stockage ON stockage.id = ba.fk_id_surface
                WHERE stockage.fk_id_variante = OLD.fk_id_variante
                AND ST_Intersects(ba.geom, OLD.geom)
            );
        END IF;

    ELSIF TG_TABLE_NAME = 'variantes' THEN
        -- Storage surfaces of the variant (with "bassins_apport" or external ones)
        stockages = ARRAY(
            SELECT ba.fk_id_surface
            FROM desimper.bassins_apport AS ba
            JOIN desimper.surfaces_projet AS stockage ON stockage.id = ba.fk_id_surface
            WHERE stockage.fk_id_variante = NEW.id
            UNION
            SELECT bae.fk_id_surface
            FROM desimper.bassins_apport_externes AS bae
            JOIN desimper.surfaces_projet AS stockage ON stockage.id = bae.fk_id_surface
            WHERE stockage.fk_id_variante = NEW.id
        );

    ELSIF TG_TABLE_NAME = 'projets' THEN
        -- Storage surfaces of the project (with "bassins_apport" or external ones)
        stockages = ARRAY(
            SELECT ba.fk_id_surface
            FROM desimper.bassins_apport AS ba
            JOIN desimper.surfaces_projet AS stockage ON stockage.id = ba.fk_id_surface
            WHERE stockage.fk_id_projet = NEW.id
            UNION
            SELECT bae.fk_id_surface
            FROM desimper.bassins_apport_externes AS bae
            JOIN desimper.surfaces_projet AS stockage ON stockage.id = bae.fk_id_surface
            WHERE stockage.fk_id_projet = NEW.id
        );
    END IF;

    -- Recompute the active surfaces of the "bassins_apport"
    FOR id_bassin IN
        SELECT DISTINCT unnest(bassins)
    LOOP
        PERFORM desimper.fill_surfaces_actives(id_bassin);
    END LOOP;

    -- Recompute the height to store, once per storage surface
    -- (storage surfaces listed above, and storage surfaces of the recomputed "bassins_apport")
    FOR id_stockage IN
        SELECT unnest(stockages)
        UNION
        SELECT ba.fk_id_surface
        FROM desimper.bassins_apport AS ba
        WHERE ba.id = ANY(bassins)
    LOOP
        PERFORM desimper.compute_storage_height(id_stockage);
    END LOOP;

    RETURN NULL;
END;
$$;


-- FUNCTION trg_after_refresh_bassins_apport()
COMMENT ON FUNCTION desimper.trg_after_refresh_bassins_apport() IS 'Fonction trigger qui recalcule les surfaces actives des bassins d''apport et les hauteurs à stocker des surfaces de stockage concernés par la modification d''un bassin d''apport, d''un bassin d''apport externe, d''une surface, de la perméabilité d''une variante ou du secteur hydrologique d''un projet';


--
-- PostgreSQL database dump complete
--



