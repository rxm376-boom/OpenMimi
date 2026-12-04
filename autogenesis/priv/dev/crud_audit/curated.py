# H = host-decided, C = contributed by guests/members, X = skip (feed/derived/aggregate)
# Hand-classified from the surface dump (event templates only); hidden templates fall back to the heuristic.
RAW = """
bake-sale: items=H orders=C
band-practice: marks=C songs=C gear=H brings=C
bar-crawl: stops=H jobs=H session_counts=X
big-days: big_days=C holidays=X
birthday-party: run_of_show=H gifts=H taken=C
book-club: progress=C reviews=C shelf=H votes=C suggestions=C
bowling-night: deposits=C
buddy-workout-tracker: workouts=C buddies=C
camping-weekend: brings=C kit=H arrivals=C plan=H costs=C
carpool-crew: pickups=C seat_claims=C drivers=C
chore-chart: done_log=C members=H jobs=H
cipher-night: stages=H solves=C run_blocks=H spread=H
class-quiz: questions=H scores=C
date-poll: bring_items=H candidate_dates=H
day-of: blocks=H updates=H highlights=C
dog-care: weights=C walks=C meals=C
egg-hunt: kit=H brought=C
event-rsvp: announcements=H bring_items=H
expense-splitter: members=C expenses=C settlements=C
family-grocery-list: items=C dishes=C
food-truck: menu=H orders=C
fundraiser: pledges=C updates=H
game-day: predictions=C snacks=C games=X table=X
game-night: players=C results=C picks=H pick_votes=C
gear-locker: plan=H gear=H restock_claims=C
gift-exchange: participants=C wishes=C
group-vote: votes=C polls=C poll_options=C
launch-party: memories=C
leaving-do: jobs=H paid_up=C
life-tracker: seats=C history=C
listening-party: picks=C
long-distance-manager: notes=C visits=C bucket=C
match-day: blocks=H updates=H jobs=H squad=H
meal-train: days=H meals=C days_board=X
mountain-hike: legs=H gear=H packed=C
move-day: jobs=H last_out=H boxes=H updates=H
oops-exchange: fine_catalog=H votes=C fines=C perk_catalog=H buyouts=C payouts=H hall_of_fame=H
personal-blog: posts=H comments=C
photo-wall: photos=C comments=C reactions=C
pickup-basketball: kit=H brought=C
poker-night: kit=H brought=C results=H
potluck: dishes=C courses=H
prediction-pool: picks=C questions=H rounds=H
project-tracker: tasks=C
recall: cards=H
reunion: place_votes=C places=C
run-club: announcements=H logs=C runs=H runs_sorted=X
score-keeper: players=C log=C matches=C game_presets=H
seated-dinner: tables=H attending=X memories=C seats=C
secret-ballot: votes=C
shift-board: shifts=H signups=C announcements=H
showcase-day: slots=H talks=C marks=C order=X
silent-auction: lots=H bids=C
sleepover: kit=H packed=C memories=C
star-bank: chores=H rewards=H members=H ledger=X
table-tournament: entrants=C
tonight-guide: watchlist=C tv_schedule=X web_schedule=X
trail-race: signatures=C waves=H posts=H marshals=C
trip-planner: stops=C packing=H expenses=C ideas=C votes=C
truth-or-dare: players=C rounds=X truths=H dares=H
tutor-schedule: slots=H
volunteer-day: shifts=H signed_up=C
yard-sale: items=H claims=C offers=C
"""
CURATED = {}
for line in RAW.strip().splitlines():
    slug, rest = line.split(":", 1)
    for kv in rest.split():
        k, v = kv.split("=")
        CURATED[(slug.strip(), k)] = v
