// Where the session data lives. Both values come from Supabase (Connect button,
// or Project Settings > API Keys). The publishable key is meant to be public:
// it only lets a page call the functions in setup.sql. Never put the secret key here.
window.TBL_CONFIG = {
  url: '',   // e.g. https://abcdefgh.supabase.co
  key: ''    // e.g. sb_publishable_...
};
