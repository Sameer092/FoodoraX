# 🍕 FoodoraX

![Expo](https://img.shields.io/badge/Expo-SDK%2052-000020?logo=expo&logoColor=white)
![React Native](https://img.shields.io/badge/React%20Native-0.76.9-61DAFB?logo=react&logoColor=black)
![Redux](https://img.shields.io/badge/Redux-4.x-764ABC?logo=redux&logoColor=white)
![Supabase](https://img.shields.io/badge/Supabase-Postgres%20%2B%20Realtime-3FCF8E?logo=supabase&logoColor=white)

> FoodoraX is a food delivery app built with React Native (Expo) and Supabase.
> It has four roles — Customer, Restaurant Owner, Delivery Rider and Admin — each with its own
> navigation stack, plus real-time order tracking and live rider location on a free OpenStreetMap map.

---

## 📱 Screens

<p align="center">
  <img src="docs/screens/home.png" width="24%" alt="Customer home: categories, featured and nearby restaurants" />
  <img src="docs/screens/restaurant.png" width="24%" alt="Restaurant menu with items added to the cart" />
  <img src="docs/screens/cart.png" width="24%" alt="Cart with a promo code applied and the order summary" />
  <img src="docs/screens/tracking.png" width="24%" alt="Order tracking with the rider on the map" />
</p>
<p align="center">
  <img src="docs/screens/chat.png" width="24%" alt="In-order chat between customer and rider" />
  <img src="docs/screens/owner.png" width="24%" alt="Restaurant owner dashboard with pending orders" />
  <img src="docs/screens/delivery.png" width="24%" alt="Rider active delivery with route and payout" />
  <img src="docs/screens/admin.png" width="24%" alt="Admin dashboard with platform revenue" />
</p>

<p align="center"><sub>
Home · Restaurant menu · Cart · Order tracking<br/>
Order chat · Owner dashboard · Rider delivery · Admin dashboard
</sub></p>

> These are previews drawn from the app's own layout and colours and filled with demo data. They are not captures from a device.

---

## 📖 Overview

One app serves all four roles: after sign-in the user's role decides which stack loads. Orders, rider locations and notifications sync over Supabase Realtime, and data access is enforced in the database with Row Level Security. Maps, geocoding and routing use OpenStreetMap services, so no Google Maps key or billing is needed.

---

## ✨ Features

### Customer
- Browse restaurants by category, featured and nearby; search
- Cart with quantity controls and promo codes (validated against the database)
- Checkout with saved address and payment method (cash on delivery or card)
- Real-time order status and live rider location on the map
- In-order chat, favorites, order history
- Reviews with separate food, delivery and overall ratings

### Restaurant Owner
- Create and configure a restaurant
- Menu management (add, edit, delete items)
- Real-time incoming orders with status updates
- Analytics: revenue, average order value, weekly and monthly totals

### Delivery Rider
- Go online/offline, see available deliveries and accept one
- Active delivery screen with the route drawn on the map (OSRM) and live location broadcast
- Earnings dashboard with distance-based payout rates

### Admin
- Platform dashboard, all orders
- Manage restaurants, riders and users; platform settings

---

## 🧱 Tech Stack

| Category | Technology |
|---|---|
| Framework | React Native 0.76.9 + Expo SDK 52 |
| Language | JavaScript (files use `.tsx`/`.ts`, type-checking is not enforced) |
| State | Redux + Redux Thunk + Redux Persist + Immutable.js |
| Navigation | React Navigation 6 (stacks + bottom tabs) |
| Forms | Formik + Yup |
| Styling | React Native `StyleSheet` + central `colors` + responsive `wp`/`hp` |
| Maps / Location | OpenStreetMap + Leaflet (WebView), Nominatim geocoding, OSRM routing, expo-location |
| Backend | Supabase — Postgres, Auth, RLS, Realtime, Storage, Edge Functions |
| Animations | Reanimated 3 + Gesture Handler |

---

## 🗂 Project Structure

```
FoodoraX/
├── App.tsx                  # Provider + PersistGate + Main
├── index.ts                 # Entry
├── babel.config.js          # Module-resolver aliases
├── supabase/
│   ├── migrations/          # 001–015: schema, RLS, roles, order chat, rider payouts…
│   └── functions/           # create-payment-intent, send-notification
└── src/
    ├── colors.ts            # Color palette
    ├── fonts.ts             # Font weights
    ├── config/constant.ts   # Env keys, tax rate, default region, OSM endpoints
    ├── library/
    │   ├── supabase.ts      # Supabase client
    │   └── location.js      # Geocoding, routing, rider location tracking
    ├── utils/utilities.ts   # wp, hp, currency, formatters
    ├── components/
    │   ├── common/          # Button, TextField, Header, Loader, EmptyState, StatusBadge…
    │   ├── map/OSMMap/      # OpenStreetMap WebView
    │   └── …                # RestaurantCard, MenuItemCard
    ├── store/               # Redux: index, reducers + one folder per domain
    │   └── Auth · Cart · Orders · Restaurants · Rider · Admin · Chat · Notifications · Users · Common · Loader
    ├── stacks/              # index (role switch), Auth/Customer/Owner/Rider/Admin stacks
    └── routes/              # Screens (folder + index.tsx)
        ├── Auth/            #   Login · SignUp · ForgotPassword
        ├── Customer/        #   Home · Search · RestaurantDetail · Cart · Checkout · OrderTracking ·
        │                    #   Orders · OrderDetail · ReviewOrder · Chat · Favorites · Profile…
        ├── Owner/           #   Dashboard · MenuManagement · OrderManagement · Analytics · RestaurantSettings…
        ├── Rider/           #   Dashboard · ActiveDelivery · Earnings
        └── Admin/           #   Dashboard · AdminOrders · ManageRestaurants · ManageRiders · ManageUsers · PlatformSettings
```

### Path aliases
`@src` `@store` `@library` `@config` `@utils` `@components` `@routes` `@stacks` `@colors` `@fonts` `@assets` (configured in `babel.config.js` + `tsconfig.json`).

---

## 🚀 Getting Started

### Prerequisites
- Node.js 20+
- A [Supabase](https://supabase.com) account
- iOS Simulator / Android Emulator, or the Expo Go app

### Installation & Run
```bash
cd FoodoraX
npm install
cp .env.example .env        # add your Supabase URL + anon key
npx expo start
```

---

## ⚙️ Environment Variables

The app reads two variables:

```bash
EXPO_PUBLIC_SUPABASE_URL=https://your-project.supabase.co
EXPO_PUBLIC_SUPABASE_ANON_KEY=your-supabase-anon-key
```

---

## 🗄 Supabase Setup

1. Create a project at [supabase.com](https://supabase.com).
2. Run the migrations in `supabase/migrations/` in order (`001` → `015`).
3. Enable the **Email** provider in **Auth → Providers**.
4. Create storage buckets: `avatars`, `restaurants`, `menu-items`, `reviews`.
5. Enable Realtime replication for `orders`, `rider_locations` and `notifications`.

---

## 💳 Payments — current status

Checkout records the chosen payment method (cash on delivery or card) on the order. A Stripe `create-payment-intent` edge function is included in `supabase/functions/`, but the mobile app does not call it yet, so no card is charged. To finish the integration, add `@stripe/stripe-react-native` and set the function's secrets:

```bash
supabase secrets set STRIPE_SECRET_KEY=sk_test_...
```

---

## 📦 Deployment

```bash
npm install -g eas-cli
eas login
eas build --platform ios       # or: --platform android
```

---

## 📄 License

MIT — for portfolio/demo use.
