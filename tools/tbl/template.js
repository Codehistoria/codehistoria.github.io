/* Starting point for a new activity. Everything here can be changed in the editor.
   This file is public, so it holds no real quiz questions or answers. */
window.TBL_TEMPLATE = {
  title: 'New activity',
  notes: '',
  source: 'the previous session',
  skip: [],
  background: [
    { text: 'How long have you been teaching?', options: ['Less than 3 years', '3 to 10 years', 'More than 10 years'] },
    { text: 'How often do you use AI tools in your work?', options: ['Rarely or never', 'Now and then', 'Most weeks'] }
  ],
  questions: [{ text: '', options: ['', '', '', ''], correct: 0, explain: '' }],
  tasks: [{ text: '', options: ['', '', '', ''] }],
  match: [
    { did: 'You answered the quiz alone, with no results shown', term: 'Individual readiness test (iRAT)' },
    { did: 'You answered the same questions again and scratched off choices', term: 'Team readiness test (tRAT)' },
    { did: 'You challenged a question with an argument and evidence', term: 'Appeals' },
    { did: 'You heard a short talk on only the hardest questions', term: 'Clarifying mini-lecture' }
  ],
  peer: {
    appreciate: ['You made sure everyone was heard', 'You explained your thinking clearly', 'You brought evidence to the discussion', 'You asked a question that moved us on', 'You were willing to change your mind', 'You kept us focused'],
    request: ['Share your view earlier', 'Give quieter people more space', 'Explain the reasons for your answer', 'Speak up when you disagree', 'Help us check the evidence before we decide', 'Keep doing what you are doing']
  },
  minutes: { lobby: 0, quiz: 10, team: 15, appeals: 8, clarify: 10, match: 5, task: 10, reveal: 5, peer: 7, debrief: 12, plan: 8, card: 0 },
  cards: {
    quiz: { title: 'You were accountable on your own first', body: 'Everyone had to commit to an answer before hearing anyone else. In Team Based Learning this is the individual readiness test, and it checks preparation rather than teaching something new.', why: 'People come to the team with a position to defend, so nobody can quietly wait for someone else to answer.' },
    team: { title: 'You taught each other', body: 'The questions were the same, but now you had to agree. Each choice told you straight away whether you were right, and a second attempt was still worth something.', why: 'Instant feedback keeps the discussion going at the moment people care most about the answer.' },
    appeals: { title: 'You went back to the evidence', body: 'An appeal is not a complaint. It asks for a reasoned argument and something from the source material to support it.', why: 'It sends people back to exactly the parts they found hardest, and it shows that a good argument can change the result.' },
    clarify: { title: 'The teaching followed the results', body: 'Only the questions the room struggled with got explained. The quiz decided what the talk was about.', why: 'Time in the room goes on what people did not understand, not on what they had already prepared.' },
    task: { title: 'Every team made the same hard choice', body: 'These tasks follow the 4S design: a significant problem, the same problem for every team, one specific choice, and simultaneous reporting.', why: 'When every choice appears at once, no team can drift towards the first answer it hears. Differences become the discussion.' },
    peer: { title: 'You were accountable to each other', body: 'In a full course, teams stay together and give each other feedback more than once, so people have a reason to prepare and a chance to improve.', why: 'Choosing something to keep and something to change makes feedback specific enough to act on.' },
    debrief: { title: 'The team’s result is part of the lesson', body: 'Compare the team with its best member. When the team does better, people can see what the discussion added. When it does not, ask whose answer went unheard.', why: 'Teams learn to work well by looking at how they worked, not only at whether they were right.' }
  }
};
