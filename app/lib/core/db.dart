import 'package:supabase_flutter/supabase_flutter.dart';

/// The one Supabase client: same database, functions and storage as the website.
SupabaseClient get db => Supabase.instance.client;
