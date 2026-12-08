<?php

/**
 * traceon_demo — « Notes de contact »
 *
 * Plugin Roundcube écrit pour Traceon (le code de Roundcube n'est pas modifié).
 * L'utilisatrice connectée ajoute une note sur un contact (adresse e-mail)
 * et recherche dans ses notes. Les notes sont stockées dans PostgreSQL.
 *
 * VERSION SÉCURISÉE (branche main). Protections, repérées dans le code par [P1] à [P4] :
 *   [P1] Anti-injection SQL : requêtes paramétrées (« ? ») via l'API base de données de Roundcube.
 *   [P2] Anti-XSS           : deux couches. À l'entrée, les balises HTML sont retirées (get_input_string) ;
 *                             à l'affichage, tout texte est échappé avec rcube::Q() (la couche principale).
 *   [P3] Anti-CSRF          : l'enregistrement n'accepte que POST, avec le jeton de session vérifié.
 *   [P4] Cloisonnement      : chaque requête filtre sur user_id ; on ne voit que SES propres notes.
 *
 * En Phase 2, les branches vuln/sqli, vuln/xss et vuln/csrf retirent volontairement P1, P2 ou P3.
 */
class traceon_demo extends rcube_plugin
{
    const TABLE      = 'traceon_contact_notes';
    const MAX_NOTE   = 1000;  // longueur maximale d'une note (caractères)
    const MAX_SEARCH = 100;   // longueur maximale du terme recherché
    const MAX_ROWS   = 50;    // nombre maximal de notes affichées

    /** @var rcmail */
    private $rc;

    public function init()
    {
        $this->rc = rcmail::get_instance();
        $this->add_texts('localization/', false);

        // Nouvelle « tâche » Roundcube : ./?_task=notes
        $this->register_task('notes');
        $this->register_action('index', [$this, 'action_index']);
        $this->register_action('save', [$this, 'action_save']);

        // Bouton « Notes » dans la barre de menu de gauche
        if (!$this->rc->output->framed) {
            $this->add_button([
                'command'    => 'notes',
                'href'       => './?_task=notes',
                'class'      => 'notes',
                'classsel'   => 'notes selected',
                'innerclass' => 'inner',
                'label'      => 'traceon_demo.notes',
                'type'       => 'link',
            ], 'taskbar');
        }
        $this->include_stylesheet($this->local_skin_path() . '/traceon_demo.css');
    }

    /**
     * Page principale : formulaire d'ajout, recherche et liste des notes.
     */
    public function action_index()
    {
        $this->ensure_table();

        // Message après un enregistrement (liste blanche : on n'affiche jamais un texte venu de l'URL)
        $msg = rcube_utils::get_input_string('_msg', rcube_utils::INPUT_GET);
        if ($msg === 'saved') {
            $this->rc->output->show_message('traceon_demo.saved', 'confirmation');
        }
        elseif ($msg === 'invalid') {
            $this->rc->output->show_message('traceon_demo.invalid', 'error');
        }

        $this->rc->output->set_pagetitle($this->gettext('notes'));
        $this->rc->output->add_handlers(['traceonnotes' => [$this, 'render_page']]);
        $this->rc->output->send('traceon_demo.notes');
    }

    /**
     * Enregistrement d'une note.
     */
    public function action_save()
    {
        // [P3] Anti-CSRF.
        // - Uniquement en POST : une simple image ou un lien piégé (requête GET)
        //   ne peut pas créer de note à l'insu de l'utilisatrice.
        // - Le jeton _token doit correspondre à celui de la session. Un site tiers ne le connaît pas.
        //   (Le cœur de Roundcube vérifie déjà le jeton de tout POST ; on le revérifie ici :
        //   défense en profondeur.)
        if ($_SERVER['REQUEST_METHOD'] !== 'POST' || !$this->rc->check_request(rcube_utils::INPUT_POST)) {
            http_response_code(403);  // vrai code « Interdit » (la page d'erreur de Roundcube garde sinon 200)
            rcube::raise_error(['code' => 403, 'message' => 'traceon_demo: requête refusée (méthode ou jeton CSRF invalide)'], true, true);
        }

        // Lecture des entrées. [P2] get_input_string(..., $allow_html = false) retire les balises HTML
        // (strip_tags) : première couche anti-XSS, à l'entrée.
        // Validation : adresse e-mail valide, note non vide et pas trop longue.
        $contact = trim(rcube_utils::get_input_string('_contact', rcube_utils::INPUT_POST));
        $note    = trim(rcube_utils::get_input_string('_note', rcube_utils::INPUT_POST));

        if (!rcube_utils::check_email($contact, false) || $note === '' || mb_strlen($note) > self::MAX_NOTE) {
            $this->rc->output->redirect(['_task' => 'notes', '_msg' => 'invalid']);
        }

        $this->ensure_table();

        // [P1] Requête paramétrée : la requête SQL et les valeurs sont transmises séparément.
        //      L'API rcube_db remplace chaque « ? » par la valeur échappée (PDO::quote) :
        //      une apostrophe dans la note reste du texte, elle ne peut pas modifier la requête.
        // [P4] user_id vient de la session, jamais du formulaire.
        $this->rc->db->query(
            'INSERT INTO ' . $this->table() . ' (user_id, contact_email, note) VALUES (?, ?, ?)',
            $this->rc->user->ID, $contact, $note
        );

        // Post/Redirect/Get : un rafraîchissement de la page ne renvoie pas le formulaire
        $this->rc->output->redirect(['_task' => 'notes', '_msg' => 'saved']);
    }

    /**
     * Contenu de la page (appelé par le template via <roundcube:object name="traceonnotes" />).
     */
    public function render_page($attrib)
    {
        $term = $this->search_term();

        return html::div(['class' => 'traceon-notes'],
            $this->form_add() . $this->form_search($term) . $this->results($term)
        );
    }

    /**
     * Formulaire d'ajout d'une note.
     */
    private function form_add()
    {
        // [P3] Jeton CSRF de la session, en champ caché du formulaire
        $token   = new html_hiddenfield(['name' => '_token', 'value' => $this->rc->get_request_token()]);
        $contact = new html_inputfield(['name' => '_contact', 'id' => 'tn-contact', 'type' => 'email',
                                        'required' => true, 'maxlength' => 255, 'class' => 'form-control']);
        $note    = new html_textarea(['name' => '_note', 'id' => 'tn-note', 'rows' => 3,
                                      'required' => true, 'maxlength' => self::MAX_NOTE, 'class' => 'form-control']);

        return html::tag('form', ['method' => 'post', 'action' => './?_task=notes&_action=save', 'class' => 'tn-box'],
            html::tag('h2', null, rcube::Q($this->gettext('addnote')))
            . $token->show()
            . html::label('tn-contact', rcube::Q($this->gettext('contact'))) . $contact->show()
            . html::label('tn-note', rcube::Q($this->gettext('note'))) . $note->show()
            . html::tag('button', ['type' => 'submit', 'class' => 'btn btn-primary'], rcube::Q($this->gettext('save')))
        );
    }

    /**
     * Formulaire de recherche (lecture seule, en GET : pas d'effet de bord, donc pas de jeton nécessaire).
     */
    private function form_search($term)
    {
        $task   = new html_hiddenfield(['name' => '_task', 'value' => 'notes']);
        // [P2] html_inputfield échappe lui-même la valeur réaffichée dans l'attribut value="..."
        $search = new html_inputfield(['name' => '_search', 'id' => 'tn-search', 'type' => 'search',
                                       'maxlength' => self::MAX_SEARCH, 'class' => 'form-control']);

        return html::tag('form', ['method' => 'get', 'action' => './', 'class' => 'tn-box tn-search'],
            $task->show()
            . html::label('tn-search', rcube::Q($this->gettext('search')))
            . $search->show($term)
            . html::tag('button', ['type' => 'submit', 'class' => 'btn btn-secondary'], rcube::Q($this->gettext('searchbutton')))
        );
    }

    /**
     * Liste des notes de l'utilisatrice, filtrée par le terme recherché.
     */
    private function results($term)
    {
        // [P4] Uniquement les notes de l'utilisatrice connectée
        $sql    = 'SELECT contact_email, note, created FROM ' . $this->table() . ' WHERE user_id = ?';
        $params = [$this->rc->user->ID];

        if ($term !== '') {
            // TRACEON-DEMO: faille volontaire, erreur 1/2 (injection SQL, CWE-89) : le terme est collé
            // directement dans la requête au lieu d'être passé en paramètre « ? ». Une apostrophe sort
            // de la chaîne SQL : la recherche  x') OR 1=1 --  affiche les notes de TOUTES les utilisatrices.
            // L'erreur 2/2 (affichage des erreurs SQL) est plus bas, dans cette même fonction.
            $sql .= " AND (contact_email ILIKE '%" . $term . "%' OR note ILIKE '%" . $term . "%')";
        }
        $sql .= ' ORDER BY created DESC';

        $res  = $this->rc->db->limitquery($sql, 0, self::MAX_ROWS, ...$params);
        $rows = '';
        $n    = 0;

        while ($res && ($row = $this->rc->db->fetch_assoc($res))) {
            $n++;
            // [P2] Chaque valeur issue de la base est échappée avant d'être insérée dans le HTML
            $rows .= html::tag('tr', null,
                html::tag('td', ['class' => 'tn-contact'], rcube::Q($row['contact_email']))
                . html::tag('td', ['class' => 'tn-note'], rcube::Q($row['note']))
                . html::tag('td', ['class' => 'tn-date'], rcube::Q($this->rc->format_date($row['created'])))
            );
        }

        $out = '';
        // TRACEON-DEMO: faille volontaire, erreur 2/2 (affichage des erreurs SQL, CWE-209) : le message
        // d'erreur de PostgreSQL est montré dans la page. Il révèle la structure de la requête et confirme
        // à l'attaquant que son injection (erreur 1/2, plus haut) atteint la base. C'est aussi ce qui
        // permet à ZAP de la détecter : sans ce message, son scan actif ne la trouve pas (faux négatif
        // constaté et documenté dans docs/journal.md).
        if ($err = $this->rc->db->is_error($res)) {
            $out .= html::p(['class' => 'tn-error'], 'Erreur SQL : ' . rcube::Q($err));
        }
        if ($term !== '') {
            // [P2] Le terme recherché est réaffiché, échappé : <script> s'affiche comme du texte
            $out .= html::p(['class' => 'tn-summary', 'id' => 'tn-summary'],
                rcube::Q($this->gettext('resultsfor')) . ' « ' . html::tag('strong', null, rcube::Q($term)) . ' » : ' . $n
            );
        }

        if ($n === 0) {
            return $out . html::p(['class' => 'tn-empty'], rcube::Q($this->gettext('nonotes')));
        }

        $head = html::tag('tr', null,
            html::tag('th', null, rcube::Q($this->gettext('contact')))
            . html::tag('th', null, rcube::Q($this->gettext('note')))
            . html::tag('th', null, rcube::Q($this->gettext('date')))
        );

        return $out . html::tag('table', ['class' => 'table tn-table', 'id' => 'tn-table'],
            html::tag('thead', null, $head) . html::tag('tbody', null, $rows)
        );
    }

    /**
     * Terme recherché, lu dans l'URL (?_search=...), nettoyé et limité en longueur.
     */
    private function search_term()
    {
        $term = trim(rcube_utils::get_input_string('_search', rcube_utils::INPUT_GET));

        return mb_substr($term, 0, self::MAX_SEARCH);
    }

    /**
     * Neutralise les jokers de LIKE (\ % _) pour qu'ils soient cherchés comme du texte.
     */
    private function escape_like($s)
    {
        return str_replace(['\\', '%', '_'], ['\\\\', '\\%', '\\_'], $s);
    }

    /**
     * Nom de la table, avec le préfixe éventuel de Roundcube, entre guillemets SQL.
     */
    private function table()
    {
        return $this->rc->db->table_name(self::TABLE, true);
    }

    /**
     * Crée la table du plugin si elle n'existe pas encore (idempotent).
     * Le nom de table est une constante du code : aucune donnée utilisatrice dans ces requêtes.
     */
    private function ensure_table()
    {
        $users = $this->rc->db->table_name('users', true);

        $this->rc->db->query(
            'CREATE TABLE IF NOT EXISTS ' . $this->table() . ' ('
            . ' note_id SERIAL PRIMARY KEY,'
            . ' user_id INTEGER NOT NULL REFERENCES ' . $users . ' (user_id) ON DELETE CASCADE ON UPDATE CASCADE,'
            . ' contact_email VARCHAR(255) NOT NULL,'
            . ' note TEXT NOT NULL CHECK (char_length(note) <= ' . self::MAX_NOTE . '),'
            . ' created TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()'
            . ')'
        );
        $this->rc->db->query(
            'CREATE INDEX IF NOT EXISTS traceon_contact_notes_user_idx ON ' . $this->table() . ' (user_id)'
        );
    }
}
