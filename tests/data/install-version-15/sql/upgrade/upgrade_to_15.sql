-- 1. Fixed label for the initial-state variant
-- The variant describing the initial state of a project is always called "État initial":
-- the label sent by the client is replaced, at creation and at each update.
-- The rule lives in the database, so that it holds whatever the client (Lizmap, QGIS, SQL).
CREATE OR REPLACE FUNCTION desimper.set_variantes_etat_initial() RETURNS trigger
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

COMMENT ON FUNCTION desimper.set_variantes_etat_initial() IS 'Fonction trigger calculant le champ etat_initial des variantes : vrai si le projet n''a pas encore de variante représentant son état initial, faux sinon.
La valeur envoyée par le client est ignorée. Elle n''est plus modifiée après la création, sauf si la variante change de projet.
Le libellé de la variante représentant l''état initial est forcé à "État initial".';

-- The trigger must also fire when only the label changes, so that it cannot be renamed
DROP TRIGGER IF EXISTS set_variantes_etat_initial ON desimper.variantes;
CREATE TRIGGER set_variantes_etat_initial
    BEFORE INSERT OR UPDATE OF etat_initial, fk_id_projet, libelle ON desimper.variantes
    FOR EACH ROW EXECUTE FUNCTION desimper.set_variantes_etat_initial();

-- Rename the existing initial-state variants
UPDATE desimper.variantes
SET libelle = 'État initial'
WHERE etat_initial
AND libelle IS DISTINCT FROM 'État initial';
