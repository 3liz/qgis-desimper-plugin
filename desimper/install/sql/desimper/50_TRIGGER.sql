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

-- bassins_apport detecter_vigilance
CREATE TRIGGER detecter_vigilance AFTER INSERT OR DELETE OR UPDATE ON desimper.bassins_apport FOR EACH ROW EXECUTE PROCEDURE desimper.detecter_vigilance();


-- bassins_apport_externes detecter_vigilance
CREATE TRIGGER detecter_vigilance AFTER INSERT OR DELETE OR UPDATE ON desimper.bassins_apport_externes FOR EACH ROW EXECUTE PROCEDURE desimper.detecter_vigilance();


-- resultats_pluie_surface_stockage detecter_vigilance
CREATE TRIGGER detecter_vigilance AFTER INSERT OR DELETE ON desimper.resultats_pluie_surface_stockage FOR EACH ROW EXECUTE PROCEDURE desimper.detecter_vigilance();


-- surfaces_projet detecter_vigilance
CREATE TRIGGER detecter_vigilance AFTER INSERT OR UPDATE ON desimper.surfaces_projet FOR EACH ROW EXECUTE PROCEDURE desimper.detecter_vigilance();


-- bassins_apport refresh_bassins_apport
CREATE TRIGGER refresh_bassins_apport AFTER INSERT OR DELETE OR UPDATE ON desimper.bassins_apport FOR EACH ROW EXECUTE PROCEDURE desimper.trg_after_refresh_bassins_apport();


-- bassins_apport_externes refresh_bassins_apport
CREATE TRIGGER refresh_bassins_apport AFTER INSERT OR DELETE OR UPDATE ON desimper.bassins_apport_externes FOR EACH ROW EXECUTE PROCEDURE desimper.trg_after_refresh_bassins_apport();


-- projets refresh_bassins_apport
CREATE TRIGGER refresh_bassins_apport AFTER UPDATE ON desimper.projets FOR EACH ROW WHEN ((old.fk_id_secteur_hydrologique IS DISTINCT FROM new.fk_id_secteur_hydrologique)) EXECUTE FUNCTION desimper.trg_after_refresh_bassins_apport();


-- surfaces_projet refresh_bassins_apport
CREATE TRIGGER refresh_bassins_apport AFTER INSERT OR DELETE OR UPDATE ON desimper.surfaces_projet FOR EACH ROW EXECUTE PROCEDURE desimper.trg_after_refresh_bassins_apport();


-- variantes refresh_bassins_apport
CREATE TRIGGER refresh_bassins_apport AFTER UPDATE ON desimper.variantes FOR EACH ROW WHEN ((old.permeabilite IS DISTINCT FROM new.permeabilite)) EXECUTE FUNCTION desimper.trg_after_refresh_bassins_apport();


-- variantes set_variantes_etat_initial
CREATE TRIGGER set_variantes_etat_initial BEFORE INSERT OR UPDATE OF etat_initial, fk_id_projet, libelle ON desimper.variantes FOR EACH ROW EXECUTE PROCEDURE desimper.set_variantes_etat_initial();


-- bassins_apport trg_aa_before_insert_or_update
CREATE TRIGGER trg_aa_before_insert_or_update BEFORE INSERT OR UPDATE ON desimper.bassins_apport FOR EACH ROW EXECUTE PROCEDURE desimper.aa_before_insert_or_update();


-- bassins_apport_externes trg_aa_before_insert_or_update
CREATE TRIGGER trg_aa_before_insert_or_update BEFORE INSERT OR UPDATE ON desimper.bassins_apport_externes FOR EACH ROW EXECUTE PROCEDURE desimper.aa_before_insert_or_update();


-- bassins_versants trg_aa_before_insert_or_update
CREATE TRIGGER trg_aa_before_insert_or_update BEFORE INSERT OR UPDATE ON desimper.bassins_versants FOR EACH ROW EXECUTE PROCEDURE desimper.aa_before_insert_or_update();


-- contextes_projets trg_aa_before_insert_or_update
CREATE TRIGGER trg_aa_before_insert_or_update BEFORE INSERT OR UPDATE ON desimper.contextes_projets FOR EACH ROW EXECUTE PROCEDURE desimper.aa_before_insert_or_update();


-- documentation trg_aa_before_insert_or_update
CREATE TRIGGER trg_aa_before_insert_or_update BEFORE INSERT OR UPDATE ON desimper.documentation FOR EACH ROW EXECUTE PROCEDURE desimper.aa_before_insert_or_update();


-- liste_contextes trg_aa_before_insert_or_update
CREATE TRIGGER trg_aa_before_insert_or_update BEFORE INSERT OR UPDATE ON desimper.liste_contextes FOR EACH ROW EXECUTE PROCEDURE desimper.aa_before_insert_or_update();


-- projets trg_aa_before_insert_or_update
CREATE TRIGGER trg_aa_before_insert_or_update BEFORE INSERT OR UPDATE ON desimper.projets FOR EACH ROW EXECUTE PROCEDURE desimper.aa_before_insert_or_update();


-- surfaces_projet trg_aa_before_insert_or_update
CREATE TRIGGER trg_aa_before_insert_or_update BEFORE INSERT OR UPDATE ON desimper.surfaces_projet FOR EACH ROW EXECUTE PROCEDURE desimper.aa_before_insert_or_update();


-- variantes trg_aa_before_insert_or_update
CREATE TRIGGER trg_aa_before_insert_or_update BEFORE INSERT OR UPDATE ON desimper.variantes FOR EACH ROW EXECUTE PROCEDURE desimper.aa_before_insert_or_update();


-- projets update_contextes_projets
CREATE TRIGGER update_contextes_projets AFTER INSERT OR UPDATE OF geom ON desimper.projets FOR EACH ROW EXECUTE PROCEDURE desimper.trg_after_projet_insert_or_update();


--
-- PostgreSQL database dump complete
--



